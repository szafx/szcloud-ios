import Foundation
import SwiftUI

/// 迅雷下载任务（云盘 10 路 Range；磁力走 Node webtorrent 桥）
final class XlTask: Identifiable {
    let id = UUID().uuidString
    var fileId = ""                 // 云盘文件 id
    var magnet = ""                 // 磁力链接（非空 = 磁力任务）
    var infoHash = ""
    var name = ""
    var size: Int64 = 0
    var done: Int64 = 0
    var speed: Int64 = 0
    var status = "queued"           // queued/preparing/downloading/paused/done/failed/canceled
    var error = ""
    var paused = false
    var cancel = false
    var abort = false
    var pauseTicket = 0             // 1.2.47: 每 pause 一次 +1 → runCloud 收尾发现票变了就作废本次 run（防快速 暂停→继续 竞态）
    var addedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var doneAt: Int64 = 0
    var saveFile = ""
    // 云盘内部
    var segDone: [Int64] = []
    var curLink = ""
    // 磁力内部（node bridge 的 torrent id）
    var magnetId = ""

    var isMagnet: Bool { !magnet.isEmpty }
}

/// 迅雷云盘下载管理（与百度 TaskManager 独立）：/drive/v1/files/{id}?usage=PLAY 直链 + 10 路 Range 并发
/// （非会员账号级聚合封顶 ~1.4MB/s；单连接 150KB/s；12-24 实测 10 并发 0 个 503、12 路开始 17% 503）
final class XunleiManager: ObservableObject {
    static let shared = XunleiManager()

    static let CONNS = 10
    static let QUEUED = "queued"
    static let PREPARING = "preparing"
    static let DOWNLOADING = "downloading"
    static let PAUSED = "paused"
    static let DONE = "done"
    static let FAILED = "failed"
    static let CANCELED = "canceled"

    @Published var rev: Int = 0

    private let lock = NSLock()
    private var all: [XlTask] = []
    private var queue: [XlTask] = []
    private let cond = NSCondition()
    private var workerStarted = false
    private var streamers: [String: [HTTPStreamer]] = [:]   // taskId → 在途

    private init() {}

    func list() -> [XlTask] {
        lock.lock(); defer { lock.unlock() }
        return all
    }

    /// 迅雷下载落 Download/迅雷云盘
    func downloadDir() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Download").appendingPathComponent("迅雷云盘")
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    static func safeName(_ n: String) -> String {
        let s = n.isEmpty ? "xl_download" : n
        return s.replacingOccurrences(of: "[\\\\/:*?\"<>|]", with: "_", options: .regularExpression)
    }

    private func uniqueFile(_ dir: URL, _ name: String) -> String {
        let base = XunleiManager.safeName(name)
        var f = dir.appendingPathComponent(base)
        if !FileManager.default.fileExists(atPath: f.path) { return f.path }
        let ns = base as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? base : ns.deletingPathExtension
        for i in 1..<10000 {
            let cand = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            f = dir.appendingPathComponent(cand)
            if !FileManager.default.fileExists(atPath: f.path) { return f.path }
        }
        return f.path
    }

    // MARK: - 云盘任务

    @discardableResult
    func addCloud(fileId: String, name: String, size: Int64) -> XlTask {
        let t = XlTask()
        t.fileId = fileId
        t.name = name
        t.size = size
        lock.lock(); all.append(t); lock.unlock()
        cond.lock(); queue.append(t); cond.signal(); cond.unlock()
        startWorkerIfNeeded()
        bump()
        return t
    }

    private func startWorkerIfNeeded() {
        lock.lock()
        let need = !workerStarted
        if need { workerStarted = true }
        lock.unlock()
        if need {
            let th = Thread { [weak self] in self?.workerLoop() }
            th.name = "xl-dl"
            th.start()
        }
    }

    private func workerLoop() {
        while true {
            cond.lock()
            while queue.isEmpty { cond.wait() }
            let t = queue.removeFirst()
            cond.unlock()
            if t.cancel || t.paused { continue }
            if t.isMagnet { runMagnet(t); continue }
            do {
                try runCloud(t)
            } catch {
                if !t.cancel && !t.paused {
                    t.status = XunleiManager.FAILED
                    t.error = error.localizedDescription
                    t.speed = 0
                }
                bump()
            }
        }
    }

    func bump() {
        DispatchQueue.main.async { self.rev &+= 1 }
    }

    private func doneOf(_ t: XlTask) -> Int64 {
        var s: Int64 = 0
        for v in t.segDone { s += v }
        return s
    }

    private func runCloud(_ t: XlTask) throws {
        let ticket0 = t.pauseTicket
        // 1.2.47: 启动链检查点（getFileLink/probeSize 可耗时数秒——期间点了暂停/删除，不能再无条件写 DOWNLOADING 盖掉 PAUSED）
        // 之前症状：暂停有效但图标弹回 ⏸（status 被 runCloud 覆盖成 downloading）
        func stopped() -> Bool { t.cancel || t.paused || t.pauseTicket != ticket0 }
        func stopNow() {
            if t.paused { t.status = XunleiManager.PAUSED }
            bump()
        }
        t.status = XunleiManager.PREPARING
        t.error = ""
        t.abort = false
        bump()
        let link = try XunleiApi.getFileLink(t.fileId)
        if stopped() { stopNow(); return }
        t.curLink = link
        var total = t.size
        if total <= 0 { total = probeSize(link) }
        if stopped() { stopNow(); return }
        if total <= 0 { throw IOException("未知文件大小") }
        t.size = total
        if t.saveFile.isEmpty { t.saveFile = uniqueFile(downloadDir(), t.name) }
        let n = XunleiManager.CONNS
        if t.segDone.count != n { t.segDone = [Int64](repeating: 0, count: n) }
        let per = (total + Int64(n) - 1) / Int64(n)

        let fm = FileManager.default
        if !fm.fileExists(atPath: t.saveFile) {
            fm.createFile(atPath: t.saveFile, contents: nil)
        }
        guard let fh = FileHandle(forWritingAtPath: t.saveFile) else { throw IOException("无法写入文件") }
        defer { try? fh.close() }
        try fh.truncate(atOffset: UInt64(total))
        let fhLock = NSLock()
        if stopped() { stopNow(); return }
        t.status = XunleiManager.DOWNLOADING
        bump()

        let group = DispatchGroup()
        let errBox = NSLock()
        var errMsg: String? = nil
        for i in 0..<n {
            let idx = i
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                defer { group.leave() }
                do {
                    try self?.segment(t, fh: fh, fhLock: fhLock, idx: idx, per: per, total: total, ticket: ticket0)
                } catch {
                    errBox.lock()
                    if errMsg == nil { errMsg = error.localizedDescription }
                    errBox.unlock()
                    t.abort = true
                }
            }
        }

        var last = doneOf(t)
        var lastT = Date().timeIntervalSince1970
        while group.wait(timeout: .now() + 0.4) == .timedOut {
            let d = doneOf(t)
            let now = Date().timeIntervalSince1970
            t.done = d
            t.speed = now > lastT ? Int64(Double(d - last) / (now - lastT)) : 0
            last = d; lastT = now
            bump()
        }
        t.done = doneOf(t)
        t.speed = 0
        if t.cancel {
            t.status = XunleiManager.CANCELED
            try? FileManager.default.removeItem(atPath: t.saveFile)
            bump()
            return
        }
        if t.paused {
            t.status = XunleiManager.PAUSED
            bump()
            return
        }
        if t.pauseTicket != ticket0 {
            // 1.2.47: 暂停后又被快速 resume（resume 已置 QUEUED 并重新入队）→ 本次 run 作废，交给队列重新调度
            // （旧代码此情形会落进 errMsg/不完整 → 先闪一下「失败」再被新 run 覆盖）
            bump()
            return
        }
        errBox.lock()
        let em = errMsg
        errBox.unlock()
        if let em = em { throw IOException(em) }
        if t.done >= total {
            t.status = XunleiManager.DONE
            t.doneAt = Int64(Date().timeIntervalSince1970 * 1000)
        } else {
            throw IOException("不完整 \(t.done)/\(total)")
        }
        bump()
    }

    /// 单段 Range 下载（可续：segDone[idx] 持久在 task 里）
    private func segment(_ t: XlTask, fh: FileHandle, fhLock: NSLock, idx: Int, per: Int64, total: Int64, ticket: Int) throws {
        let start = Int64(idx) * per
        var end = min(total, start + per) - 1
        if start > end { return }
        let segLen = end - start + 1
        var failures = 0
        while t.segDone[idx] < segLen {
            // 1.2.47: pauseTicket 变了=本次 run 已作废（暂停后快速继续由新 run 接管）→ 段线程退出
            if t.paused || t.cancel || t.abort || t.pauseTicket != ticket { return }
            var pos = start + t.segDone[idx]
            do {
                guard let url = URL(string: t.curLink) else { throw IOException("直链非法") }
                var req = URLRequest(url: url)
                req.timeoutInterval = 30
                req.setValue("bytes=\(pos)-\(end)", forHTTPHeaderField: "Range")
                // 1.2.46: 试用链（trial=2）必须 Chrome-34 UA，否则 403
                req.setValue(t.curLink.contains("trial=2") ? XunleiTrialModel.UA_CHROME34 : XunleiApi.UA,
                             forHTTPHeaderField: "User-Agent")
                let st = HTTPStreamer()
                lockStreamer(t.id, st, add: true)
                defer { lockStreamer(t.id, st, add: false) }
                let code = try st.run(req) { data in
                    // 逐块写入（fh 共享 → 锁）
                    fhLock.lock()
                    do {
                        try fh.seek(toOffset: UInt64(pos))
                        fh.write(data)
                    } catch { }
                    fhLock.unlock()
                    pos += Int64(data.count)
                    t.segDone[idx] += Int64(data.count)
                }
                st.finish()
                if code == 206 || code == 200 {
                    if code == 200 && start > 0 { throw IOException("服务器忽略 Range") }
                    if t.segDone[idx] >= segLen { break }
                    // 正常读完但没到 end（连接被掐）→ 重试
                    failures += 1
                    if failures >= 6 { throw IOException("分段未完成 \(t.segDone[idx])/\(segLen)") }
                    Thread.sleep(forTimeInterval: 0.4 + 0.4 * Double(failures))
                    continue
                }
                // 非 200/206：403/410 → 链过期重取
                if (code == 403 || code == 410) && failures < 2 {
                    failures += 1
                    if let nl = try? XunleiApi.getFileLink(t.fileId), !nl.isEmpty {
                        t.curLink = nl
                        continue
                    }
                }
                throw IOException("迅雷 HTTP \(code)")
            } catch {
                if t.paused || t.cancel || t.abort || t.pauseTicket != ticket { return }
                if error.localizedDescription.contains("HTTP 403") || error.localizedDescription.contains("HTTP 410") {
                    if failures < 2, let nl = try? XunleiApi.getFileLink(t.fileId), !nl.isEmpty {
                        failures += 1
                        t.curLink = nl
                        continue
                    }
                }
                failures += 1
                if failures >= 6 { throw error }
                Thread.sleep(forTimeInterval: 0.4 + 0.4 * Double(failures))
            }
        }
    }

    private func lockStreamer(_ taskId: String, _ s: HTTPStreamer, add: Bool) {
        lock.lock()
        if add { streamers[taskId, default: []].append(s) }
        else { streamers[taskId] = (streamers[taskId] ?? []).filter { $0 !== s } }
        lock.unlock()
    }

    private func abortStreamers(_ t: XlTask) {
        lock.lock()
        let ss = streamers[t.id] ?? []
        lock.unlock()
        for s in ss { s.abort() }
    }

    private func probeSize(_ link: String) -> Int64 {
        guard let url = URL(string: link) else { return 0 }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue(link.contains("trial=2") ? XunleiTrialModel.UA_CHROME34 : XunleiApi.UA, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var total: Int64 = 0
        let task = URLSession.shared.dataTask(with: req) { _, resp, _ in
            defer { sem.signal() }
            if let cr = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/") {
                total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 20)
        return total
    }

    // MARK: - 磁力（平替：Node 内置 webtorrent 桥，见 MagnetBridge.swift）

    private func runMagnet(_ t: XlTask) {
        MagnetBridge.shared.run(t)
    }

    @discardableResult
    func addMagnet(_ uri: String) -> XlTask {
        let t = XlTask()
        t.magnet = MagnetBridge.withTrackers(uri.trimmingCharacters(in: .whitespacesAndNewlines))
        t.name = "磁力任务"
        t.infoHash = MagnetBridge.parseInfoHash(t.magnet)
        t.status = MagnetBridge.parseInfoHash(t.magnet).isEmpty ? XunleiManager.FAILED : XunleiManager.PREPARING
        if t.status == XunleiManager.FAILED { t.error = "磁力链接无效（无 btih）" }
        lock.lock(); all.append(t); lock.unlock()
        if t.status != XunleiManager.FAILED {
            cond.lock(); queue.append(t); cond.signal(); cond.unlock()
            startWorkerIfNeeded()
        }
        bump()
        return t
    }

    // MARK: - 控制

    func pause(_ t: XlTask) {
        // 1.2.47: 只有进行中/排队态可暂停（多选批量暂停可能带上已完成任务——不能把 DONE 改成 PAUSED）
        guard t.status == XunleiManager.QUEUED || t.status == XunleiManager.PREPARING || t.status == XunleiManager.DOWNLOADING else { return }
        t.paused = true
        t.pauseTicket += 1
        abortStreamers(t)
        if t.isMagnet { MagnetBridge.shared.pause(t) }
        t.status = XunleiManager.PAUSED
        t.speed = 0
        bump()
    }

    func resume(_ t: XlTask) {
        if t.cancel { return }
        // 1.2.47: 只有暂停态才可继续（防止重复入队 → 同任务双 run 竞态）
        guard t.status == XunleiManager.PAUSED else { return }
        t.paused = false
        if t.isMagnet {
            MagnetBridge.shared.resume(t)
            t.status = XunleiManager.DOWNLOADING
            bump()
            return
        }
        t.status = XunleiManager.QUEUED
        cond.lock(); queue.append(t); cond.signal(); cond.unlock()
        bump()
    }

    /// 1.2.47: 试用窗口刚打开 → 给正在跑的云盘任务换 trial 链并掐断在途连接（段线程会用新链重请求）
    func applyTrialLinks() {
        for t in list() where !t.isMagnet {
            guard t.status == XunleiManager.DOWNLOADING || t.status == XunleiManager.PREPARING else { continue }
            DispatchQueue.global().async { [weak self] in
                guard let link = try? XunleiApi.getFileLink(t.fileId), !link.isEmpty else { return }
                if link != t.curLink {
                    t.curLink = link
                    self?.abortStreamers(t)
                }
            }
        }
    }

    /// 失败任务重试（云盘：segDone 保留 → 断点续传）
    func retry(_ t: XlTask) {
        guard t.status == XunleiManager.FAILED || t.status == XunleiManager.CANCELED else { return }
        t.error = ""
        t.cancel = false; t.paused = false; t.abort = false
        t.status = XunleiManager.QUEUED
        if t.isMagnet { t.magnetId = "" }
        cond.lock(); queue.append(t); cond.signal(); cond.unlock()
        bump()
    }

    func cancel(_ t: XlTask) {
        t.cancel = true
        t.paused = false
        abortStreamers(t)
        if t.isMagnet { MagnetBridge.shared.remove(t) }
        t.status = XunleiManager.CANCELED
        t.speed = 0
        bump()
    }

    func remove(_ t: XlTask) {
        if !t.cancel { cancel(t) }
        lock.lock()
        all.removeAll { $0 === t }
        lock.unlock()
        bump()
    }
}
