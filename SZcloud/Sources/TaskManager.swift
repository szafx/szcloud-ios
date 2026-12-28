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
    // 1.2.22: 多任务并行（慢任务让路）→ 运行中任务集合
    private var running: [BFTask] = []
    private var helperActive = false
    private let cond = NSCondition()
    private var workerStarted = false
    private var cooldownUntil: Int64 = 0
    private var dlnaNonMediaBlocked = false
    private var notifAsked = false
    // 在途 HTTPStreamer：暂停/取消时从 UI 线程直接 abort → 不等当前 4MB 块流完，暂停毫秒级生效
    private let streamerLock = NSLock()

    private func setActiveStreamer(_ t: BFTask, _ s: HTTPStreamer?) {
        streamerLock.lock()
        if let s = s { streamerByTask[ObjectIdentifier(t)] = s } else { streamerByTask.removeValue(forKey: ObjectIdentifier(t)) }
        streamerLock.unlock()
    }

    private var streamerByTask: [ObjectIdentifier: HTTPStreamer] = [:]   // 1.2.22: 按任务
    private var parStreamersByTask: [ObjectIdentifier: [HTTPStreamer]] = [:]   // 并行分块（1.2.15，按任务）

    private func addParStreamer(_ t: BFTask, _ s: HTTPStreamer) {
        streamerLock.lock()
        parStreamersByTask[ObjectIdentifier(t), default: []].append(s)
        streamerLock.unlock()
    }

    private func removeParStreamer(_ t: BFTask, _ s: HTTPStreamer) {
        streamerLock.lock()
        let k = ObjectIdentifier(t)
        parStreamersByTask[k] = (parStreamersByTask[k] ?? []).filter { $0 !== s }
        streamerLock.unlock()
    }

    private func abortParStreamers(_ t: BFTask) {
        streamerLock.lock(); let ss = parStreamersByTask[ObjectIdentifier(t)] ?? []; streamerLock.unlock()
        for x in ss { x.abort() }
    }

    /** 打断某个任务的在途请求（仅该任务） */
    private func abortTask(_ t: BFTask) {
        streamerLock.lock(); let s = streamerByTask[ObjectIdentifier(t)]; streamerLock.unlock()
        s?.abort()
        abortParStreamers(t)     // 并行分块（1.2.15）的在途请求
        PcdnClient.cancelAll(t)  // PCDN 并行 worker 的在途 URLSession task（按任务）
    }

    /// 1.2.22 慢任务让路：任务进慢速链（csl≠0 通用路线 / 普通通道）→ 从队列挑一个「非慢候选」并行跑。
    /// 非慢候选 = 小文件（size < ~300MB，locatedownload 对这类一般给 csl=0 快链）。最多 1 个 helper。
    @discardableResult
    private func scheduleHelper() -> Bool {
        cond.lock()
        // 1.2.24: helper 已在跑（快通道）→ 不再让路/不再拉起 —— 慢任务并行（此前 return true 会把刚恢复的慢任务又 yield 回去）
        if helperActive { cond.unlock(); return false }
        let FAST_MAX: Int64 = 300 * 1024 * 1024
        var idx = -1
        for (i, q) in queue.enumerated() {
            if q.size > 0 && q.size < FAST_MAX && !q.pauseRequested && !q.cancelRequested { idx = i; break }
        }
        var cand: BFTask? = nil
        if idx >= 0 {
            cand = queue.remove(at: idx)
            cand?.queued = false
            helperActive = true
        }
        cond.unlock()
        guard let c = cand else { return false }
        let th = Thread { [weak self] in
            self?.runTask(c)
            self?.helperActive = false
            if self?.scheduleHelper() != true { self?.resumeYielded() }   // 1.2.23: 快任务跑完 → 恢复挂起的慢任务
        }
        th.name = "bd-dl-helper"
        th.start()
        return true
    }

    /// 1.2.23: 有没有慢任务在等（挂起中）或在跑（slowRoute）
    private func hasSlowWaiting() -> Bool {
        if running.contains(where: { $0.slowRoute }) { return true }
        return all.contains { $0.yielded && $0.status == BFTask.PAUSED }
    }

    /// 1.2.23: 挂起一个正在跑的慢任务让路（内部，非用户暂停）
    private func yieldRunning(_ t: BFTask) {
        t.yielded = true
        t.note = "慢速让路中 · 等快任务跑完自动恢复"
        t.pauseRequested = true
        abortTask(t)   // 立刻掐断在途连接 → runTask 走 PausedError → status=PAUSED
    }

    /// 1.2.23: 快任务全部跑完 → 自动恢复被挂起的慢任务（断点续传）
    private func resumeYielded() {
        let rs = all.filter { $0.yielded && $0.status == BFTask.PAUSED && !$0.removed && !$0.cancelRequested }
        for a in rs { resume(a) }
    }

    /// 1.2.23 速度慢判定：在跑任务（PCDN 等）持续 20s 速度 <300KB/s → 视同慢任务（让路）
    private func startSlowWatchdog() {
        let th = Thread { [weak self] in
            while true {
                Thread.sleep(forTimeInterval: 5)
                guard let self = self else { return }
                let now = Date().timeIntervalSince1970
                var kickSlow: [BFTask] = []
                for t in self.running {
                    if t.status != BFTask.DOWNLOADING || t.slowRoute { continue }
                    if t.speed > 0 && t.speed < 300_000 {
                        if t.slowSince == 0 {
                            t.slowSince = now
                        } else if now - t.slowSince >= 20 {
                            t.slowRoute = true
                            t.slowSince = 0
                            kickSlow.append(t)
                        }
                    } else {
                        t.slowSince = 0
                    }
                }
                if !kickSlow.isEmpty && self.scheduleHelper() {
                    for t in kickSlow where t.status == BFTask.DOWNLOADING && !t.yielded {
                        self.yieldRunning(t)
                    }
                }
            }
        }
        th.name = "bd-slow-watchdog"
        th.start()
    }

    private init() {
        BaiduApi.cookie = Prefs.cookie
        cooldownUntil = Prefs.cooldownUntil
        restore()
        startWorker()
        startSlowWatchdog()
    }

    func bump() { DispatchQueue.main.async { self.rev &+= 1 } }
    func list() -> [BFTask] { all }
    func currentTask() -> BFTask? { running.first }
    func isBusy() -> Bool { cond.lock(); defer { cond.unlock() }; return !running.isEmpty || !queue.isEmpty }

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
        if t.queued { cond.unlock(); return }
        t.queued = true
        queue.append(t)
        cond.signal()
        let slowWait = hasSlowWaiting()
        cond.unlock()
        // 1.2.23: 有慢任务在等/在跑 → 拉起快任务；并把正在跑的慢任务挂起让路
        if slowWait && scheduleHelper() {
            for r in running where r.slowRoute && r.status == BFTask.DOWNLOADING && !r.yielded {
                yieldRunning(r)
            }
        }
    }

    func pause(_ t: BFTask) {
        cond.lock(); defer { cond.unlock() }
        if BFTask.QUEUED == t.status {
            t.pauseRequested = true
            t.status = BFTask.PAUSED
            persist()
        } else if BFTask.DOWNLOADING == t.status || BFTask.PREPARING == t.status {
            t.pauseRequested = true
            if running.contains(where: { $0 === t }) { abortTask(t) }   // 立刻掐断该任务在途请求
        }
    }

    func resume(_ t: BFTask) {
        guard BFTask.PAUSED == t.status else { return }
        t.pauseRequested = false
        t.cancelRequested = false
        t.yielded = false
        t.slowRoute = false
        t.slowSince = 0
        if t.note.hasPrefix("慢速让路中") { t.note = "" }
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
            guard let self = self else { return }
            for c in self.running {
                if c.status == BFTask.DOWNLOADING || c.status == BFTask.PREPARING {
                    self.pause(c)
                    self.resumeWhenPaused(c, tries: 16)
                }
            }
        }
    }

    private func resumeWhenPaused(_ c: BFTask, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            if c.status == BFTask.PAUSED { self.resume(c) }
            // 1.2.24: 无条件重试（原 && c.pauseRequested 在竞态下会提前断链 → 用券后任务卡「已暂停」）
            else if tries > 0 { self.resumeWhenPaused(c, tries: tries - 1) }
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
        } else if running.contains(where: { $0 === t }) {
            abortTask(t)
        }
    }

    func remove(_ t: BFTask) {
        t.removed = true
        t.cancelRequested = true
        t.pauseRequested = false
        // 1.2.47: 正在下载时删除 = 立刻停止（掐断在途请求；此前只是置标志等下一检查点）
        cond.lock()
        let wasRunning = running.contains(where: { $0 === t })
        cond.unlock()
        if wasRunning { abortTask(t) }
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

    /// PCDN 诊断日志（Documents/pcdn_diag.log，一行一条）
    private func pcdnDiag(_ s: String) {
        let url = downloadRoot().appendingPathComponent("pcdn_diag.log")
        let line = "\(Int(Date().timeIntervalSince1970)) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // 1.2.18: PCDN 无节点/无 fgid 记忆 → 30 分钟跳过 PCDN 阶段
    private var pcdnSkipUntil: [String: TimeInterval] = [:]

    private func is31329(_ e: Error) -> Bool {
        (e as? IOException)?.message.contains("31329") == true
    }

    struct Resolved {
        var dlink: String
        var tempCopy: String?
    }

    /// 下载根目录：Documents/Download（本地 tab 的根；下面再分 百度网盘/迅雷云盘 子目录，对齐安卓 Dirs）
    func downloadRoot() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Download")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 百度网盘下载目录：Documents/Download/百度网盘（1.2.46: 与迅雷云盘分文件夹）
    func downloadDir() -> URL {
        let dir = downloadRoot().appendingPathComponent("百度网盘")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func runTask(_ t: BFTask) {
        if t.removed { return }
        running.append(t)
        defer {
            running.removeAll { $0 === t }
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
            persist()
            bump()

            let video = BaiduApi.isVideoName(t.name)
            if t.pauseRequested { throw PausedError() }
            if t.cancelRequested { throw CanceledError() }
            t.status = BFTask.DOWNLOADING
            t.runStartAt = Date().timeIntervalSince1970
            t.runStartDone = t.done
            bump()

            var done = false

            // ① 主通道 PCDN（bcsp2p 多源直拉，8 连接并行 1MiB 块，免券、无账号风控、全文件类型）
            // 1.2.18: PCDN 无节点/无 fgid 记忆 30 分钟 → 下次直接跳过 PCDN 阶段（省启动等待）
            var skipPcdn = (pcdnSkipUntil[t.path] ?? 0) > Date().timeIntervalSince1970
            // 1.2.27: 刚用券（boost 结束 55s 内或正在窗口内）→ 跳过 PCDN，直奔通用路线 csl=0（券冲刺的前提）
            if Int64(Date().timeIntervalSince1970 * 1000) - Prefs.boostUntil < 55_000 { skipPcdn = true }
            if !skipPcdn {
                t.route = TaskManager.ROUTE_PCDN
                t.note = ""
                persist()
                bump()
                resumeYielded()   // 1.2.24: PCDN 是快通道（不占账号带宽）→ 被挂起的慢任务不必干等，恢复并行
                do {
                    try downloadPcdn(t)
                    done = true
                } catch let e as PausedError { throw e
                } catch let e as CanceledError { throw e
                } catch {
                    // PCDN 失败（无节点/拉块全灭）→ 静默降级通用路线；错误写 Documents/pcdn_diag.log
                    let em = (error as? IOException)?.message ?? "\(error)"
                    pcdnDiag("fail: " + em)
                    if em.contains("无可用节点") || em.contains("fgid") {
                        pcdnSkipUntil[t.path] = Date().timeIntervalSince1970 + 1800
                    }
                }
            }

            if !done {
                // ② 通用路线：locatedownload 动态签名链（csl=0 = 小文件/券窗口满速）
                t.route = TaskManager.ROUTE_GENERAL
                t.note = ""
                persist()
                bump()
                var glink: String? = nil
                do {
                    glink = try BaiduSign.resolve(t.path)
                } catch let e as PausedError { throw e
                } catch let e as CanceledError { throw e
                } catch { pcdnDiag("通用路线 resolve fail: " + ((error as? IOException)?.message ?? "\(error)")); glink = nil }

                // 1.2.28: 券链(csl=0)失败（冲刺止/403）→ 清直链缓存 + 重新 resolve 一次：
                //   窗口内 → 再拿 csl=0 续跑；窗口外 → resolve 自动落到 origin=player 的 csl=1001
                //   （~1MB/s 通用慢链），不再直接掉 80KB/s 普通通道。
                var reResolved = false
                while !done, let g = glink, BaiduSign.cslOf(g) == "0" {
                    resumeYielded()   // 1.2.24: csl=0 快链 → 被挂起的慢任务恢复并行
                    do {
                        try download(t, dlink: g, chunk: BaiduSign.CHUNK, ua: BaiduSign.appUa())
                        done = true
                    } catch let e as PausedError { throw e
                    } catch let e as CanceledError { throw e
                    } catch { pcdnDiag("通用路线(csl0) fail: " + ((error as? IOException)?.message ?? "\(error)")) }
                    if done || reResolved { break }
                    reResolved = true
                    BaiduSign.invalidateDlinkCache()
                    glink = nil
                    do {
                        glink = try BaiduSign.resolve(t.path)
                    } catch let e as PausedError { throw e
                    } catch let e as CanceledError { throw e
                    } catch { pcdnDiag("通用路线 re-resolve fail: " + ((error as? IOException)?.message ?? "\(error)")) }
                }
                if !done, let g = glink, BaiduSign.cslOf(g) != "0" {
                    // csl≠0（大文件限速）：视频先试 dlna（多媒体路线 csl=0 5-11MB/s），其余走 origin=player 链（csl=1001 ~1MB/s）
                    if video {
                        do {
                            let rr = try resolveFastDlink(t)
                            if !rr.dlink.isEmpty {
                                t.route = TaskManager.ROUTE_FAST
                                persist()
                                resumeYielded()   // 1.2.24: 多媒体路线快通道 → 被挂起的慢任务恢复并行
                                r = rr
                                try download(t, dlink: rr.dlink, chunk: BaiduSign.CHUNK, ua: BaiduApi.UA_DL)   // 1.2.15: 多媒体路线也走并行分块
                                done = true
                            }
                        } catch let e as PausedError { throw e
                        } catch let e as CanceledError { throw e
                        } catch { pcdnDiag("多媒体路线 fail: " + ((error as? IOException)?.message ?? "\(error)")) }
                    }
                    if !done {
                        t.route = TaskManager.ROUTE_GENERAL
                        if g.contains("csl=80") { t.note = "大文件被百度限速 · 用券可提速" }
                        persist()
                        bump()
                        t.slowRoute = true
                        if scheduleHelper() {  // 1.2.23: 有快任务在跑/被拉起 → 挂起让路（跑完自动恢复）
                            t.yielded = true
                            t.note = "慢速让路中 · 等快任务跑完自动恢复"
                            t.status = BFTask.PAUSED
                            persist()
                            bump()
                            return
                        }
                        do {
                            try download(t, dlink: g, chunk: BaiduSign.CHUNK, ua: BaiduSign.appUa())
                            done = true
                        } catch let e as PausedError { throw e
                        } catch let e as CanceledError { throw e
                        } catch { pcdnDiag("通用路线(csl≠0) fail: " + ((error as? IOException)?.message ?? "\(error)")) }
                    }
                }
                // ③ 最后兜底：普通通道（filemetas，csl=80 慢速）
                if !done && t.fsId > 0 {
                    t.route = TaskManager.ROUTE_PLAIN
                    t.note = "快通道失败 → 普通通道（慢）"
                    persist()
                    t.slowRoute = true
                    if scheduleHelper() {  // 1.2.23: 有快任务在跑/被拉起 → 挂起让路
                        t.yielded = true
                        t.note = "慢速让路中 · 等快任务跑完自动恢复"
                        t.status = BFTask.PAUSED
                        persist()
                        bump()
                        return
                    }
                    let links = try BaiduApi.fileMetasDlink(t.fsId)
                    // 1.2.18: filemetas dlink 只认 ≤4MB 有界 Range（开区间 Range → 403 hitcode:104）→ 4MB 串行分块
                    do {
                        try download(t, dlink: links, chunk: BaiduSign.CHUNK, ua: BaiduApi.UA_DL, serialOnly: true)
                    } catch let e as PausedError { throw e
                    } catch let e as CanceledError { throw e
                    } catch {
                        pcdnDiag("普通通道 fail: " + ((error as? IOException)?.message ?? "\(error)"))
                        throw error
                    }
                    done = true
                }
                if !done { throw IOException("所有通道均失败") }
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
        running.removeAll { $0 === t }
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
    /// serialOnly: true = 强制串行分块（普通通道 filemetas 链接，1.2.18）
    private func download(_ t: BFTask, dlink: String, chunk: Int64, ua: String, serialOnly: Bool = false) throws {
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
                    // 1.2.15: 通用路线(csl=0/1001) 与 dlna 走 IDM 式并行分块（csl=80 并行无效→保持单连接串行）
                    if limit <= 0 && !serialOnly && !dlink.contains("csl=80") {
                        try streamParallel(t, dlink: dlink, fh: fh, offset: offset, total: total, chunk: chunk, ua: ua)
                    } else {
                        try streamChunked(t, dlink: dlink, fh: fh, offset: offset, total: total, limit: limit, chunk: chunk, ua: ua)
                    }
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
                let em = (error as? IOException)?.message ?? ""
                if em.contains("HTTP 403") { break }   // 1.2.28: 死链 403 → 同链重试无意义，尽快交上层换链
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
        setActiveStreamer(t, streamer)
        defer { setActiveStreamer(t, nil) }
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
        setActiveStreamer(t, streamer)
        defer { setActiveStreamer(t, nil); streamer.finish() }
        while pos < total {
            if t.cancelRequested { throw CanceledError() }
            if t.pauseRequested { throw PausedError() }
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

    /// IDM 式并行分块下载（1.2.15）：chunk(4MB) 块 × N 线程 Range 并发，乱序写 .part；
    /// 失败/暂停截回连续完整前缀（续传从 part 长度按块对齐重来）。csl=1001 风险大→4 线程，其余 8。
    private func streamParallel(_ t: BFTask, dlink: String, fh: FileHandle, offset: Int64, total: Int64, chunk: Int64, ua: String) throws {
        let NW = dlink.contains("csl=100") ? 4 : 16   // 1.2.16: csl=0/dlna 16 路
        var off = offset / chunk * chunk           // 对齐到块边界（不足一块的残段作废重下）
        if off != offset {
            try? fh.truncate(atOffset: UInt64(off))
            t.done = off
        }
        let firstBlock = off / chunk
        let lastBlock = (total - 1) / chunk
        let lock = NSLock()
        var next = firstBlock
        var failure: Error? = nil
        var doneBits = [Bool](repeating: false, count: Int(lastBlock - firstBlock + 1))
        var contigNext = firstBlock
        var written: Int64 = 0
        var live: Int64 = 0   // 1.2.19: 在途字节（块内已收到未落盘）→ 速度/进度实时（原来按 4MB 块跳变=锯齿）
        let nw = min(NW, Int(lastBlock - firstBlock + 1))
        let group = DispatchGroup()
        // 1.2.27: 10s 券冲刺（§22 实验）——券窗口 csl=0 链 TTL ~60s：resolve 后 50s 时把剩余按
        //   ≤52MB 切片、最多 32 路并发 pre-open 大 Range（签名只在受理时校验 → 受理后过 TTL 仍续流）
        let viaBoostMs = Int64(Date().timeIntervalSince1970 * 1000) - Prefs.boostUntil
        let sprintEligible = dlink.contains("csl=0") && viaBoostMs < 55_000
        let sprintAt = Date().timeIntervalSince1970 + 50.0
        var sprintFired = false

        func fireSprint(_ fromBlock: Int64) {
            let SLICE_BLOCKS: Int64 = 13   // 13×4MB = 52MB（§22：54MB ok / 56MB → 403 hitcode:104）
            let MAX_SLICES = 32
            let nb = lastBlock - fromBlock + 1
            if nb <= 0 { return }
            let slices = min(MAX_SLICES, Int((nb + SLICE_BLOCKS - 1) / SLICE_BLOCKS))
            self.pcdnDiag("sprint-fire from=\(fromBlock) blocks=\(nb) slices=\(slices)")
            for si in 0..<slices {
                let b0 = fromBlock + Int64(si) * SLICE_BLOCKS
                let b1 = min(lastBlock, b0 + SLICE_BLOCKS - 1)
                let lo = b0 * chunk
                let hi = min(total, (b1 + 1) * chunk)
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { group.leave() }
                    let streamer = HTTPStreamer()
                    self.addParStreamer(t, streamer)
                    defer { self.removeParStreamer(t, streamer); streamer.finish() }
                    var ok = false
                    var liveAdd: Int64 = 0
                    var pos = lo
                    do {
                        guard let url = URL(string: dlink) else { throw IOException("bad url") }
                        var req = URLRequest(url: url)
                        req.httpMethod = "GET"
                        req.timeoutInterval = 60
                        req.setValue(ua, forHTTPHeaderField: "User-Agent")
                        if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
                        req.setValue("bytes=\(lo)-\(hi - 1)", forHTTPHeaderField: "Range")
                        let code = try streamer.run(req) { piece in
                            lock.lock()
                            let left = hi - pos
                            if left > 0 {
                                let take = piece.prefix(Int(left))
                                do { try fh.seek(toOffset: UInt64(pos)); try fh.write(contentsOf: take) } catch { }
                                pos += Int64(take.count)
                                live += Int64(take.count)
                                liveAdd += Int64(take.count)
                            }
                            lock.unlock()
                        }
                        if code != 206 && code != 200 { throw IOException("sprint HTTP \(code)") }
                        if pos < hi { throw IOException("sprint 短读 \(pos - lo)/\(hi - lo)") }
                        ok = true
                    } catch {
                        lock.lock(); live -= liveAdd; lock.unlock()
                        if t.cancelRequested { lock.lock(); if failure == nil { failure = CanceledError() }; lock.unlock() }
                        else if t.pauseRequested { lock.lock(); if failure == nil { failure = PausedError() }; lock.unlock() }
                    }
                    if ok {
                        lock.lock()
                        let got = hi - lo
                        live -= got
                        written += got
                        for b in b0...b1 { doneBits[Int(b - firstBlock)] = true }
                        while contigNext <= lastBlock && doneBits[Int(contigNext - firstBlock)] { contigNext += 1 }
                        lock.unlock()
                    }
                }
            }
        }

        for _ in 0..<nw {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let streamer = HTTPStreamer()
                self.addParStreamer(t, streamer)
                defer { self.removeParStreamer(t, streamer); streamer.finish() }
                while true {
                    lock.lock()
                    let failedNow = failure != nil
                    lock.unlock()
                    if failedNow { return }
                    if t.cancelRequested { lock.lock(); if failure == nil { failure = CanceledError() }; lock.unlock(); return }
                    if t.pauseRequested { lock.lock(); if failure == nil { failure = PausedError() }; lock.unlock(); return }
                    lock.lock()
                    let sfNow = sprintFired
                    lock.unlock()
                    if sfNow { return }   // 1.2.27: 冲刺已开（大 Range 接管剩余）→ 小任务收工
                    lock.lock()
                    let b = next
                    next += 1
                    lock.unlock()
                    if b > lastBlock { return }
                    let lo = b * chunk
                    let hi = min(total, lo + chunk)
                    let want = Int(hi - lo)
                    var data: Data? = nil
                    var lastE: Error? = nil
                    for _ in 0..<3 where data == nil {
                        if t.cancelRequested { lock.lock(); if failure == nil { failure = CanceledError() }; lock.unlock(); return }
                        if t.pauseRequested { lock.lock(); if failure == nil { failure = PausedError() }; lock.unlock(); return }
                        guard let url = URL(string: dlink) else { break }
                        var req = URLRequest(url: url)
                        req.httpMethod = "GET"
                        req.timeoutInterval = 60
                        req.setValue(ua, forHTTPHeaderField: "User-Agent")
                        if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
                        req.setValue("bytes=\(lo)-\(hi - 1)", forHTTPHeaderField: "Range")
                        var buf = Data()
                        buf.reserveCapacity(want)
                        do {
                            let code = try streamer.run(req) { piece in
                                if buf.count < want {
                                    let take = piece.prefix(want - buf.count)
                                    buf.append(take)
                                    lock.lock(); live += Int64(take.count); lock.unlock()   // 1.2.19: 块内实时计数
                                }
                            }
                            if code == 200 && lo > 0 { throw IOException("Range 被忽略") }
                            if code != 206 && code != 200 { throw IOException("HTTP \(code)") }
                            if buf.count < want { throw IOException("短读 \(buf.count)/\(want)") }
                            data = buf
                        } catch {
                            if t.pauseRequested || t.cancelRequested {
                                lock.lock(); if failure == nil { failure = t.cancelRequested ? CanceledError() : PausedError() }; lock.unlock()
                                return
                            }
                            lock.lock(); live -= Int64(buf.count); lock.unlock()   // 1.2.19: 回滚本 attempt 的 live 计数
                            lastE = error
                            Thread.sleep(forTimeInterval: 0.8)
                        }
                    }
                    guard let blockData = data else {
                        lock.lock(); if failure == nil { failure = lastE ?? IOException("block fail") }; lock.unlock()
                        return
                    }
                    lock.lock()
                    do {
                        try fh.seek(toOffset: UInt64(lo))
                        try fh.write(contentsOf: blockData)
                    } catch {
                        if failure == nil { failure = error }
                        lock.unlock()
                        return
                    }
                    written += Int64(want)
                    live -= Int64(want)   // 1.2.19: 落盘完成，live → written
                    doneBits[Int(b - firstBlock)] = true
                    while contigNext <= lastBlock && doneBits[Int(contigNext - firstBlock)] { contigNext += 1 }
                    lock.unlock()
                }
            }
        }
        // 主线程：进度/速度 EMA（500ms 节拍）+ 暂停/取消打断
        var lastT = Date().timeIntervalSince1970
        var lastBytes = off
        while group.wait(timeout: .now() + 0.1) == .timedOut {
            if t.cancelRequested { lock.lock(); if failure == nil { failure = CanceledError() }; lock.unlock() }
            if t.pauseRequested { lock.lock(); if failure == nil { failure = PausedError() }; lock.unlock() }
            lock.lock(); let bad = failure != nil; lock.unlock()
            if bad { abortParStreamers(t) }
            let now = Date().timeIntervalSince1970
            // 1.2.27: 券冲刺时点到了 → 停小任务，把 from=next 起的剩余按 52MB 切片并发 pre-open
            if sprintEligible && !bad && now >= sprintAt {
                var fromB: Int64 = -1
                lock.lock()
                if !sprintFired { sprintFired = true; fromB = next }
                lock.unlock()
                if fromB >= 0 { fireSprint(fromB) }
            }
            if now - lastT >= 0.5 {
                lock.lock(); let cur = off + written + live; lock.unlock()
                t.done = cur
                let inst = Double(cur - lastBytes) / (now - lastT)
                t.speed = t.speed <= 0 ? Int64(inst) : Int64(Double(t.speed) * 0.6 + inst * 0.4)
                lastT = now
                lastBytes = cur
            }
        }
        lock.lock()
        let fin = off + written
        let cn = contigNext
        let errFin = failure
        lock.unlock()
        t.done = fin
        t.speed = 0
        if let e = errFin {
            // 失败/暂停：.part 截回连续完整前缀（并行写块跳号留洞 → 续传/重试后文件损坏）
            let contigEnd = max(off, min(total, cn * chunk))
            try? fh.truncate(atOffset: UInt64(contigEnd))
            t.done = contigEnd
            throw e
        }
        if cn <= lastBlock {
            // 1.2.27: 冲刺后仍有缺口（无 failure）→ 截回连续前缀并按未完成抛错（上层续传/降级）
            let contigEnd = max(off, min(total, cn * chunk))
            try? fh.truncate(atOffset: UInt64(contigEnd))
            t.done = contigEnd
            throw IOException("未完成（券冲刺止） \(cn)/\(lastBlock + 1)")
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
