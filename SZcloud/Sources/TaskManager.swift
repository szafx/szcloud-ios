import Foundation
import UIKit
import UserNotifications

/// 流式 HTTP（URLSession data delegate）：逐块回调；支持同步阻塞等待
final class HTTPStreamer: NSObject, URLSessionDataDelegate {
    private var session: URLSession!
    private let sem = DispatchSemaphore(value: 0)
    private(set) var statusCode = -1
    private var contentRange: String? = nil
    private var streamError: Error? = nil
    private var task: URLSessionDataTask? = nil
    private var onBytes: ((Data) -> Void)? = nil

    /// 同步执行；返回 HTTP 状态码；数据经 onBytes 回调（在 session 队列上）。
    /// 可复用：连续多次 run 共用同一个 URLSession（HTTP keep-alive 连接复用，省 TLS 握手）。
    func run(_ request: URLRequest, onBytes: @escaping (Data) -> Void) throws -> Int {
        self.onBytes = onBytes
        statusCode = -1
        contentRange = nil
        streamError = nil
        if session == nil {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = request.timeoutInterval
            config.timeoutIntervalForResource = 3600 * 6
            session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        }
        task = session.dataTask(with: request)
        task?.resume()
        sem.wait()
        if let e = streamError { throw e }
        return statusCode
    }

    func finish() {
        session?.finishTasksAndInvalidate()
        session = nil
    }

    /// 暂停/取消用：立刻掐掉在途请求（didCompleteWithError 立即回调 → run 尽快返回）
    func abort() {
        task?.cancel()
    }

    var responseContentRange: String? { contentRange }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
            contentRange = http.value(forHTTPHeaderField: "Content-Range")
        }
        completionHandler(statusCode == 200 || statusCode == 206 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        onBytes?(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as NSError? {
            // 被我们主动取消（200/206 之外的响应）不当错误
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled && (statusCode != 200 && statusCode != 206) && streamError == nil {
                // statusCode 由 didReceive response 设置
            } else if streamError == nil {
                streamError = error
            }
        }
        sem.signal()
    }
}

/// 下载任务管理器（安卓 TaskManager.java 1:1 移植）。
/// 严禁并发：单 worker 严格串行（队列逐个执行），单任务单连接下载。
final class TaskManager: ObservableObject {
    static let shared = TaskManager()

    static let ROUTE_FAST = "多媒体路线"
    static let ROUTE_GENERAL = "通用路线"
    static let ROUTE_PLAIN = "普通通道"
    static let ROUTE_PCDN = "PCDN通道"

    @Published var rev: Int = 0

    private let app = "bdfast"
    private var queue: [BFTask] = []
    private var all: [BFTask] = []
    private var current: BFTask? = nil
    private let cond = NSCondition()
    private var workerStarted = false
    private var cooldownUntil: Int64 = 0
    private var dlnaNonMediaBlocked = false
    // 连续下载主动软休息：满 5 分钟 → 停 60 秒（.part 续传自动继续），防连续长下载触发风控
    private var softBreakDeadline: TimeInterval = 0
    static let SOFT_BREAK_SECS: TimeInterval = 300
    static let SOFT_BREAK_PAUSE: TimeInterval = 60
    private var notifAsked = false
    // 在途 HTTPStreamer：暂停/取消时从 UI 线程直接 abort → 不等当前 4MB 块流完，暂停毫秒级生效
    private let streamerLock = NSLock()
    private var activeStreamer: HTTPStreamer? = nil

    private func setActiveStreamer(_ s: HTTPStreamer?) {
        streamerLock.lock(); activeStreamer = s; streamerLock.unlock()
    }

    private func abortActiveStreamer() {
        streamerLock.lock(); let s = activeStreamer; streamerLock.unlock()
        s?.abort()
        PcdnClient.cancelAll()   // PCDN 并行 worker 的在途 URLSession task 也掐断
    }

    private init() {
        BaiduApi.cookie = Prefs.cookie
        cooldownUntil = Prefs.cooldownUntil
        restore()
        startWorker()
    }

    func bump() { DispatchQueue.main.async { self.rev &+= 1 } }
    func list() -> [BFTask] { all }
    func currentTask() -> BFTask? { current }
    func isBusy() -> Bool { cond.lock(); defer { cond.unlock() }; return current != nil || !queue.isEmpty }

    private func startWorker() {
        guard !workerStarted else { return }
        workerStarted = true
        let t = Thread { [weak self] in self?.loop() }
        t.name = "bd-dl-worker"
        t.start()
    }

    private func loop() {
        while true {
            cond.lock()
            while queue.isEmpty { cond.wait() }
            let t = queue.removeFirst()
            cond.unlock()
            t.queued = false
            AudioKeepAlive.shared.start()   // 下载期间静音保活：退后台不被挂起（无感：音量 0 + 不写 NowPlaying）
            runTask(t)
            cond.lock()
            let idle = queue.isEmpty
            cond.unlock()
            if idle { AudioKeepAlive.shared.stop() }
        }
    }

    // MARK: - 队列

    func add(_ path: String, _ name: String, _ size: Int64, _ fsId: Int64) -> BFTask {
        let id = String(UInt64.random(in: 0...UInt64.max), radix: 16)
        let t = BFTask(id: id, path: path, name: name, size: size, fsId: fsId)
        all.append(t)
        enqueue(t)
        persist()
        bump()
        return t
    }

    private func enqueue(_ t: BFTask) {
        cond.lock()
        defer { cond.unlock() }
        if t.queued { return }
        t.queued = true
        queue.append(t)
        cond.signal()
    }

    func pause(_ t: BFTask) {
        cond.lock(); defer { cond.unlock() }
        if BFTask.QUEUED == t.status {
            t.pauseRequested = true
            t.status = BFTask.PAUSED
            persist()
        } else if BFTask.DOWNLOADING == t.status || BFTask.PREPARING == t.status {
            t.pauseRequested = true
            abortActiveStreamer()   // 立刻掐断在途请求（否则要等当前 4MB 块流完才暂停）
        }
    }

    func resume(_ t: BFTask) {
        guard BFTask.PAUSED == t.status else { return }
        t.pauseRequested = false
        t.cancelRequested = false
        t.status = BFTask.QUEUED
        enqueue(t)
        persist()
        bump()
    }

    /// 用券成功（服务器已对账号放开 csl=0）：清直链缓存；正在下载的当前任务 暂停→恢复
    /// （resume 后 runTask 会重新 resolve → 拿到 csl=0 快链 → .part 断点续传，不丢进度）
    func boostRefresh() {
        BaiduSign.invalidateDlinkCache()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let c = self.current else { return }
            if c.status == BFTask.DOWNLOADING || c.status == BFTask.PREPARING {
                self.pause(c)
                self.resumeWhenPaused(c, tries: 16)
            }
        }
    }

    private func resumeWhenPaused(_ c: BFTask, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            if c.status == BFTask.PAUSED { self.resume(c) }
            else if tries > 0 && c.pauseRequested { self.resumeWhenPaused(c, tries: tries - 1) }
        }
    }

    func retry(_ t: BFTask) {
        guard BFTask.FAILED == t.status || BFTask.CANCELED == t.status else { return }
        t.error = ""
        t.cancelRequested = false
        t.pauseRequested = false
        t.status = BFTask.QUEUED
        enqueue(t)
        persist()
        bump()
    }

    func redownload(_ t: BFTask) {
        t.error = ""
        t.cancelRequested = false
        t.pauseRequested = false
        t.removed = false
        t.done = 0
        t.doneAt = 0
        t.status = BFTask.QUEUED
        enqueue(t)
        persist()
        bump()
    }

    func cancel(_ t: BFTask) {
        t.cancelRequested = true
        if BFTask.QUEUED == t.status {
            t.status = BFTask.CANCELED
            persist()
            bump()
        } else {
            abortActiveStreamer()
        }
    }

    func remove(_ t: BFTask) {
        t.removed = true
        t.cancelRequested = true
        t.pauseRequested = false
        all.removeAll { $0 === t }
        persist()
        bump()
    }

    func removeFinished() {
        all.removeAll { BFTask.DONE == $0.status || BFTask.CANCELED == $0.status }
        persist()
        bump()
    }

    // MARK: - 持久化

    private func persistFile() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("tasks.json")
    }

    func persist() {
        var arr: [[String: Any]] = []
        for t in all {
            arr.append([
                "id": t.id, "path": t.path, "name": t.name, "fsId": t.fsId,
                "saveName": t.saveName, "size": t.size, "done": t.done,
                "status": t.status, "error": t.error,
                "kind": t.archiveKind ?? "", "route": t.route, "doneAt": t.doneAt
            ])
        }
        if let data = try? JSONSerialization.data(withJSONObject: arr) {
            try? data.write(to: persistFile(), options: .atomic)
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: persistFile()),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        for o in arr {
            let t = BFTask(id: (o["id"] as? String) ?? UUID().uuidString,
                           path: (o["path"] as? String) ?? "",
                           name: (o["name"] as? String) ?? "",
                           size: (o["size"] as? NSNumber)?.int64Value ?? 0,
                           fsId: (o["fsId"] as? NSNumber)?.int64Value ?? 0)
            t.saveName = (o["saveName"] as? String) ?? ""
            t.done = (o["done"] as? NSNumber)?.int64Value ?? 0
            t.error = (o["error"] as? String) ?? ""
            let kd = (o["kind"] as? String) ?? ""
            if !kd.isEmpty { t.archiveKind = kd }
            t.route = (o["route"] as? String) ?? ""
            t.doneAt = (o["doneAt"] as? NSNumber)?.int64Value ?? 0
            let st = (o["status"] as? String) ?? BFTask.DONE
            if st == BFTask.DONE || st == BFTask.FAILED {
                t.status = st
            } else {
                t.status = BFTask.PAUSED
            }
            all.append(t)
        }
    }

    // MARK: - 下载执行（单 worker 串行）

    struct CanceledError: Error {}
    struct PausedError: Error {}

    private func is31329(_ e: Error) -> Bool {
        (e as? IOException)?.message.contains("31329") == true
    }

    struct Resolved {
        var dlink: String
        var tempCopy: String?
    }

    func downloadDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Download")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func runTask(_ t: BFTask) {
        if t.removed { return }
        current = t
        defer {
            current = nil
            endBgGrace()
        }
        beginBgGrace()
        var r: Resolved? = nil
        defer {
            // 改名副本必须在下载结束后再删（dlink 与网盘文件存在性挂钩）
            if let tc = r?.tempCopy { try? BaiduApi.deleteFile(tc) }
        }
        do {
            if t.pauseRequested { t.status = BFTask.PAUSED; bump(); return }
            if Int64(Date().timeIntervalSince1970 * 1000) < cooldownUntil {
                t.status = BFTask.FAILED
                let min = max(1, (cooldownUntil - Int64(Date().timeIntervalSince1970 * 1000)) / 60000 + 1)
                t.error = "风控冷却中，\(min) 分钟后再试"
                bump()
                scheduleRequeueAfterCooldown(t)
                return
            }
            t.status = BFTask.PREPARING
            t.note = ""
            let savedRoute = t.route          // 上次已确定的路线标签（空 = 首次）
            persist()
            bump()

            let video = BaiduApi.isVideoName(t.name)
            var resolved: Resolved? = nil
            // 路线决策：有标签 → 按标签路线走（续传/重试不再重新探测）；
            // 首次（无标签）才探：视频必试 dlna；非视频在本会话未被拒过时探一次
            // （有 .part 续传的跳过 dlna：非媒体必被拒，探测还可能在 200 时把 .part 清空重下）
            var tryDlna: Bool
            if savedRoute == TaskManager.ROUTE_FAST {
                tryDlna = true
            } else if savedRoute == TaskManager.ROUTE_GENERAL || savedRoute == TaskManager.ROUTE_PLAIN || savedRoute == TaskManager.ROUTE_PCDN {
                tryDlna = false
            } else {
                var partSize: Int64 = 0
                let pn = t.saveName.isEmpty ? t.name : t.saveName
                if let a = try? FileManager.default.attributesOfItem(atPath: downloadDir().appendingPathComponent(pn + ".part").path)[.size] as? NSNumber {
                    partSize = a.int64Value
                }
                tryDlna = video || (!dlnaNonMediaBlocked && partSize == 0)
            }
            if tryDlna {
                do {
                    resolved = try resolveFastDlink(t)
                } catch let pe as PausedError { throw pe
                } catch let ce as CanceledError { throw ce
                } catch {
                    resolved = nil
                }
            }
            if t.pauseRequested { throw PausedError() }
            if t.cancelRequested { throw CanceledError() }
            t.status = BFTask.DOWNLOADING
            softBreakDeadline = Date().timeIntervalSince1970 + TaskManager.SOFT_BREAK_SECS
            bump()

            var done = false
            if let rr = resolved {
                t.route = TaskManager.ROUTE_FAST
                persist()
                r = rr
                do {
                    try download(t, dlink: rr.dlink, chunk: 0, ua: BaiduApi.UA_DL)
                    done = true
                } catch let e as PausedError { throw e
                } catch let e as CanceledError { throw e
                } catch {
                    if is31329(error) && !video { dlnaNonMediaBlocked = true }
                }
            }
            if !done {
                do {
                    t.route = TaskManager.ROUTE_GENERAL
                    persist()
                    let glink = try BaiduSign.resolve(t.path)
                    if BaiduSign.cslOf(glink) == "0" {
                        // 小文件 csl=0 满速
                        if glink.contains("csl=80") { t.note = "大文件被百度限速 · 用券可提速" }
                        try download(t, dlink: glink, chunk: BaiduSign.CHUNK, ua: BaiduSign.appUa())
                    } else {
                        // 大文件被限速（csl≠0）：先试 PCDN 通道（官方同款 bcsp2p 多源 ~2-3MB/s 免券）；失败回落 player 链（csl=1001）
                        var pcdnOk = false
                        do {
                            t.route = TaskManager.ROUTE_PCDN
                            t.note = ""
                            persist()
                            bump()
                            try downloadPcdn(t)
                            pcdnOk = true
                        } catch let e as PausedError { throw e
                        } catch let e as CanceledError { throw e
                        } catch {
                            t.route = TaskManager.ROUTE_GENERAL
                            if glink.contains("csl=80") { t.note = "大文件被百度限速 · 用券可提速" }
                            persist()
                            bump()
                        }
                        if !pcdnOk {
                            try download(t, dlink: glink, chunk: BaiduSign.CHUNK, ua: BaiduSign.appUa())
                        }
                    }
                    done = true
                } catch let e as PausedError { throw e
                } catch let e as CanceledError { throw e
                } catch {
                    if t.fsId > 0 {
                        t.route = TaskManager.ROUTE_PLAIN
                        t.note = "通用路线失败 → 普通通道（慢）"
                        persist()
                        let links = try BaiduApi.fileMetasDlink(t.fsId)
                        try download(t, dlink: links, chunk: 0, ua: BaiduApi.UA_DL)
                        done = true
                    } else {
                        throw error
                    }
                }
            }
            polyStrip(t)
            let f = downloadDir().appendingPathComponent(t.saveName.isEmpty ? t.name : t.saveName)
            if let kind = ArchiveUtil.sniff(f) { t.archiveKind = kind }
            t.note = ""
            t.status = BFTask.DONE
            t.doneAt = Int64(Date().timeIntervalSince1970 * 1000)
            t.speed = 0
        } catch is PausedError {
            t.status = BFTask.PAUSED
            t.speed = 0
        } catch is CanceledError {
            t.status = BFTask.CANCELED
            t.speed = 0
        } catch {
            t.speed = 0
            let msg = (error as? IOException)?.message ?? error.localizedDescription
            if msg.contains("hitcode:106") {
                cooldownUntil = Int64(Date().timeIntervalSince1970 * 1000) + 15 * 60 * 1000
                Prefs.cooldownUntil = cooldownUntil
            }
            if t.pauseRequested {
                t.status = BFTask.PAUSED
            } else if t.cancelRequested {
                t.status = BFTask.CANCELED
            } else {
                t.status = BFTask.FAILED
                t.error = msg
            }
        }
        current = nil
        persist()
        bump()
        if BFTask.DONE == t.status && !t.removed { notifyDone(t) }
        if t.status == BFTask.FAILED && !t.removed &&
            (t.error.contains("hitcode:106") || t.error.contains("风控冷却中")) {
            scheduleRequeueAfterCooldown(t)
        }
    }

    // MARK: - 后台延寿（beginBackgroundTask：退后台后多 ~30 秒执行时间，过期系统收回）

    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid

    private func beginBgGrace() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.bgTaskId == .invalid else { return }
            self.bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "bd-fast-download") { [weak self] in
                self?.endBgGrace()
            }
        }
    }

    private func endBgGrace() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.bgTaskId != .invalid else { return }
            UIApplication.shared.endBackgroundTask(self.bgTaskId)
            self.bgTaskId = .invalid
        }
    }

    /// 撞限频（106）/ 冷却中：冷却时间到点后自动重新入队继续（.part 续传，不用手点重试）
    private func scheduleRequeueAfterCooldown(_ t: BFTask) {
        let waitMs = max(0, cooldownUntil - Int64(Date().timeIntervalSince1970 * 1000))
        let wait = Double(waitMs) / 1000.0 + 2.0
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self else { return }
            self.cond.lock()
            let still = t.status == BFTask.FAILED && !t.removed &&
                (t.error.contains("hitcode:106") || t.error.contains("风控冷却中"))
            if still {
                t.error = ""
                t.status = BFTask.QUEUED
            }
            self.cond.unlock()
            if still {
                self.enqueue(t)
                self.persist()
                self.bump()
            }
        }
    }

    private func resolveFastDlink(_ t: BFTask) throws -> Resolved {
        if BaiduApi.isVideoName(t.name) {
            return Resolved(dlink: try BaiduApi.mediaInfo(t.path), tempCopy: nil)
        }
        // 改名副本：不只改后缀，名字也改成视频风格（VID_…mp4）
        let dest = BaiduApi.dirOf(t.path)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let base = "VID_" + fmt.string(from: Date())
        var lastErr: Error? = nil
        var newPath: String? = nil
        for i in 0..<4 {
            let nn = i == 0 ? base + ".mp4" : base + "_\(i).mp4"
            do {
                newPath = try BaiduApi.copyFile(t.path, dest, nn)
                break
            } catch { lastErr = error }
        }
        guard let np = newPath else { throw IOException("改名副本失败: \(lastErr?.localizedDescription ?? "?")") }
        do {
            let dlink = try BaiduApi.mediaInfo(np)
            return Resolved(dlink: dlink, tempCopy: np)
        } catch {
            try? BaiduApi.deleteFile(np)
            throw error
        }
    }

    static func safeName(_ n: String) -> String {
        var s = n
        for ch in ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"] {
            s = s.replacingOccurrences(of: ch, with: "_")
        }
        return s.isEmpty ? "download.bin" : s
    }

    /// polyglot 自动剥头：「视频/图片头 + zip/7z/rar」但文件名是视频的伪装文件 → 剥离前缀还原原名
    private func polyStrip(_ t: BFTask) {
        do {
            let dir = downloadDir()
            let nm = t.saveName.isEmpty ? t.name : t.saveName
            if !BaiduApi.isVideoName(nm) { return }
            let f = dir.appendingPathComponent(nm)
            guard FileManager.default.fileExists(atPath: f.path) else { return }
            guard let hit = ArchiveUtil.polyglotPrefix(f) else { return }
            let off = hit.offset
            var stripped = nm
            if stripped.lowercased().hasSuffix(".mp4") { stripped = String(stripped.dropLast(4)) }
            if stripped.isEmpty { stripped = "poly_\(Int(Date().timeIntervalSince1970))" }
            var dst = dir.appendingPathComponent(stripped)
            if FileManager.default.fileExists(atPath: dst.path) {
                let dot = stripped.lastIndex(of: ".")
                let base = dot != nil ? String(stripped[..<dot!]) : stripped
                let ext = dot != nil ? String(stripped[dot!...]) : ""
                var i = 1
                while i < 1000 && FileManager.default.fileExists(atPath: dst.path) {
                    dst = dir.appendingPathComponent("\(base) (\(i))\(ext)")
                    i += 1
                }
            }
            try ArchiveUtil.stripPrefix(f, off: off, to: dst)
            try? FileManager.default.removeItem(at: f)
            t.saveName = dst.lastPathComponent
            t.note = "已自动剥离伪装头 → \(dst.lastPathComponent)"
        } catch { }
    }

    /// PCDN通道下载（.part 断点续传；任何环节失败抛错 → 上层回落通用路线 player 链）
    private func downloadPcdn(_ t: BFTask) throws {
        let dir = downloadDir()
        var nm = TaskManager.safeName(t.saveName.isEmpty ? t.name : t.saveName)
        var dst = dir.appendingPathComponent(nm)
        var part = dir.appendingPathComponent(nm + ".part")
        var ci = 1
        while !FileManager.default.fileExists(atPath: part.path) && FileManager.default.fileExists(atPath: dst.path) {
            let dot = nm.lastIndex(of: ".")
            let base = dot != nil ? String(nm[..<dot!]) : nm
            let suffix = dot != nil ? String(nm[dot!...]) : ""
            nm = "\(base) (\(ci))\(suffix)"
            ci += 1
            dst = dir.appendingPathComponent(nm)
            part = dir.appendingPathComponent(nm + ".part")
        }
        t.saveName = nm

        let (fgidHex, fsize) = try PcdnClient.fgid(t.path)
        if fsize <= 0 { throw IOException("pcdn fsize 无效") }
        t.size = fsize

        let fm = FileManager.default
        var offset: Int64 = fm.fileExists(atPath: part.path) ? fileSize(part) : 0
        if offset > fsize {
            offset = 0
            try? fm.removeItem(at: part)
        }
        t.done = offset
        if offset == fsize && fsize > 0 {
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: part, to: dst)
            return
        }
        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        let fh = try FileHandle(forWritingTo: part)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(offset))

        try PcdnClient.stream(t: t, fh: fh, offset: offset, total: fsize, fgidHex: fgidHex)

        try? fh.synchronize()
        let partLen = fileSize(part)
        if partLen < fsize { throw IOException("文件不完整 \(partLen)/\(fsize)") }
        t.speed = 0
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: part, to: dst)
    }

    /// 单连接顺序下载 + .part 断点续传 + 冲突自动改名；chunk>0 时按块串行 Range（通用路线 4MB 上限）
    private func download(_ t: BFTask, dlink: String, chunk: Int64, ua: String) throws {
        let dir = downloadDir()
        var nm = TaskManager.safeName(t.saveName.isEmpty ? t.name : t.saveName)
        var dst = dir.appendingPathComponent(nm)
        var part = dir.appendingPathComponent(nm + ".part")
        var ci = 1
        while !FileManager.default.fileExists(atPath: part.path) && FileManager.default.fileExists(atPath: dst.path) {
            let dot = nm.lastIndex(of: ".")
            let base = dot != nil ? String(nm[..<dot!]) : nm
            let suffix = dot != nil ? String(nm[dot!...]) : ""
            nm = "\(base) (\(ci))\(suffix)"
            ci += 1
            dst = dir.appendingPathComponent(nm)
            part = dir.appendingPathComponent(nm + ".part")
        }
        t.saveName = nm

        var total = t.size
        if total <= 0 { total = probeSize(dlink, ua) }
        if total <= 0 { throw IOException("无法确定文件大小") }
        t.size = total

        let fm = FileManager.default
        var offset: Int64 = fm.fileExists(atPath: part.path) ? fileSize(part) : 0
        if offset > total {
            offset = 0
            try? fm.removeItem(at: part)
        }
        t.done = offset

        if offset == total && total > 0 {
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: part, to: dst)
            return
        }

        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        let fh = try FileHandle(forWritingTo: part)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(offset))

        let limit = Int64(Prefs.speedLimitKB) * 1024
        var lastErr: Error? = nil
        for attempt in 0..<3 {
            if t.pauseRequested { throw PausedError() }
            if t.cancelRequested { throw CanceledError() }
            do {
                if chunk > 0 {
                    try streamChunked(t, dlink: dlink, fh: fh, offset: offset, total: total, limit: limit, chunk: chunk, ua: ua)
                } else {
                    try streamOnce(t, dlink: dlink, fh: fh, offset: offset, total: total, limit: limit, ua: ua)
                }
                lastErr = nil
                break
            } catch let e as PausedError { throw e
            } catch let e as CanceledError { throw e
            } catch {
                lastErr = error
                offset = fileSize(part)
                t.done = offset
                try? fh.seek(toOffset: UInt64(offset))
                if attempt < 2 { Thread.sleep(forTimeInterval: 1.5) }
            }
        }
        if let e = lastErr { throw e }
        try? fh.synchronize()
        let partLen = fileSize(part)
        if partLen < t.size { throw IOException("文件不完整 \(partLen)/\(t.size)") }
        t.speed = 0
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: part, to: dst)
    }

    private func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 从 offset 处发起 Range 单连接流式下载
    private func streamOnce(_ t: BFTask, dlink: String, fh: FileHandle, offset: Int64, total: Int64, limit: Int64, ua: String) throws {
        guard let url = URL(string: dlink) else { throw IOException("dlink 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 60
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
        if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }

        var pos = offset
        var lastT = Date().timeIntervalSince1970
        var lastBytes = offset
        var paceStart = lastT
        var paceBytes = offset
        var errHolder: Error? = nil
        var resetDone = false

        let streamer = HTTPStreamer()
        setActiveStreamer(streamer)
        defer { setActiveStreamer(nil) }
        let code: Int
        do {
        code = try streamer.run(req) { data in
            if errHolder != nil { return }
            if t.cancelRequested { errHolder = CanceledError(); return }
            if t.pauseRequested { errHolder = PausedError(); return }
            if offset > 0 && streamer.statusCode == 200 && !resetDone {
                // 服务端忽略 Range（200）→ 从头重下
                resetDone = true
                try? fh.truncate(atOffset: 0)
                try? fh.seek(toOffset: 0)
                pos = 0
                t.done = 0
            }
            do {
                try fh.write(contentsOf: data)
            } catch { errHolder = error; return }
            pos += Int64(data.count)
            t.done = pos
            let now = Date().timeIntervalSince1970
            if now - lastT >= 0.5 {
                let inst = Double(pos - lastBytes) / (now - lastT)
                t.speed = t.speed <= 0 ? Int64(inst) : Int64(Double(t.speed) * 0.6 + inst * 0.4)   // EMA 平滑，数字不乱跳
                lastT = now
                lastBytes = pos
            }
            if limit > 0 {
                let should = Double((pos - paceBytes) * 1000 / limit)
                let elapsed = now - paceStart
                if should > elapsed { Thread.sleep(forTimeInterval: (should - elapsed) / 1000.0) }
            }
        }
        } catch {
            // 被 abort() 掐断的请求：按暂停/取消归类，别当网络错误去重试
            if t.pauseRequested { throw PausedError() }
            if t.cancelRequested { throw CanceledError() }
            throw error
        }
        if let e = errHolder { throw e }
        if code != 200 && code != 206 {
            throw IOException("HTTP \(code)")
        }
        // 若中途要求取消/暂停（流结束时才检测到）
        if t.cancelRequested { throw CanceledError() }
        if t.pauseRequested { throw PausedError() }
        if pos < total { throw IOException("连接提前结束 \(pos)/\(total)") }
    }

    /// 通用路线分块串行下载：每请求 Range ≤chunk（4MB）
    private func streamChunked(_ t: BFTask, dlink: String, fh: FileHandle, offset: Int64, total: Int64, limit: Int64, chunk: Int64, ua: String) throws {
        var pos = offset
        var lastT = Date().timeIntervalSince1970
        var lastBytes = pos
        var paceStart = lastT
        var paceBytes = pos
        let streamer = HTTPStreamer()          // 整轮分块共用一个 session（keep-alive 复用连接）
        setActiveStreamer(streamer)
        defer { setActiveStreamer(nil); streamer.finish() }
        while pos < total {
            if t.cancelRequested { throw CanceledError() }
            if t.pauseRequested { throw PausedError() }
            // 连续下载满 5 分钟：主动软休息 60 秒（.part 续传，自动继续），降低连续长下载风控
            if Date().timeIntervalSince1970 >= softBreakDeadline {
                t.note = "连续下载 5 分钟 · 休息 60 秒后自动继续"
                t.speed = 0
                bump()
                let until = Date().timeIntervalSince1970 + TaskManager.SOFT_BREAK_PAUSE
                while Date().timeIntervalSince1970 < until {
                    if t.cancelRequested { throw CanceledError() }
                    if t.pauseRequested { throw PausedError() }
                    Thread.sleep(forTimeInterval: 0.5)
                }
                t.note = ""
                bump()
                softBreakDeadline = Date().timeIntervalSince1970 + TaskManager.SOFT_BREAK_SECS
            }
            let end = min(pos + chunk - 1, total - 1)
            guard let url = URL(string: dlink) else { throw IOException("dlink 非法") }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 60
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
            req.setValue("bytes=\(pos)-\(end)", forHTTPHeaderField: "Range")

            var want = end - pos + 1
            var got: Int64 = 0
            var errHolder: Error? = nil
            let code: Int
            do {
            code = try streamer.run(req) { data in
                if errHolder != nil { return }
                if t.cancelRequested { errHolder = CanceledError(); return }
                if t.pauseRequested { errHolder = PausedError(); return }
                let take = Int(min(Int64(data.count), want - got))
                if take <= 0 { return }
                do { try fh.write(contentsOf: data.prefix(take)) } catch { errHolder = error; return }
                got += Int64(take)
                pos += Int64(take)
                t.done = pos
                let now = Date().timeIntervalSince1970
                if now - lastT >= 0.5 {
                    let inst = Double(pos - lastBytes) / (now - lastT)
                    t.speed = t.speed <= 0 ? Int64(inst) : Int64(Double(t.speed) * 0.6 + inst * 0.4)   // EMA 平滑，数字不乱跳
                    lastT = now
                    lastBytes = pos
                }
                if limit > 0 {
                    let should = Double((pos - paceBytes) * 1000 / limit)
                    let elapsed = now - paceStart
                    if should > elapsed { Thread.sleep(forTimeInterval: (should - elapsed) / 1000.0) }
                }
            }
            } catch {
                // 被 abort() 掐断的请求：按暂停/取消归类，别当网络错误去重试
                if t.pauseRequested { throw PausedError() }
                if t.cancelRequested { throw CanceledError() }
                throw error
            }
            if let e = errHolder { throw e }
            if code != 206 && code != 200 {
                throw IOException("HTTP \(code)")
            }
            if got < want { throw IOException("分块提前结束 \(pos)/\(total)") }
            _ = want
        }
    }

    /// 用 Range 0-0 探测文件总大小
    private func probeSize(_ dlink: String, _ ua: String) -> Int64 {
        guard let url = URL(string: dlink) else { return 0 }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let sem = DispatchSemaphore(value: 0)
        var size: Int64 = 0
        let task = URLSession.shared.dataTask(with: req) { _, resp, _ in
            defer { sem.signal() }
            if let http = resp as? HTTPURLResponse, let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/") {
                size = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        task.resume()
        sem.wait()
        return size
    }

    // MARK: - 通知

    private func notifyDone(_ t: BFTask) {
        DispatchQueue.main.async {
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
                let content = UNMutableNotificationContent()
                content.title = "下载完成"
                content.body = t.displayName
                let req = UNNotificationRequest(identifier: "done-\(t.id)", content: content, trigger: nil)
                center.add(req)
            }
        }
    }
}
