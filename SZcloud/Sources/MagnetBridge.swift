import Foundation

/// 磁力下载平替（iOS 无 libtorrent）：内置 Node（nodejs-mobile，弹幕引擎同一个进程）里跑 webtorrent（纯 JS），
/// Swift 侧经本地 HTTP 127.0.0.1:9323 桥接 add/status/pause/resume/remove。
/// 文件落 Download/迅雷云盘/<torrent 名>/…（webtorrent path 选项）。
final class MagnetBridge {
    static let shared = MagnetBridge()
    static let BASE = "http://127.0.0.1:9323"

    static let TRACKERS = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://tracker.dler.org:6969/announce",
        "udp://opentracker.i2p.rocks:6969/announce",
        "http://tracker.opentrackr.org:1337/announce",
    ]

    // MARK: - magnet 解析

    static func parseInfoHash(_ magnet: String) -> String {
        let low = magnet.lowercased()
        guard let r = low.range(of: "urn:btih:") else { return "" }
        var h = ""
        for ch in low[r.upperBound...] {
            if "0123456789abcdef".contains(ch) { h.append(ch) } else { break }
        }
        if h.count == 40 { return h }
        // base32 编码（32 字符）→ hex
        let b32 = String(low[r.upperBound...].prefix(32))
        if b32.count == 32 {
            let hex = base32ToHex(b32)
            if hex.count == 40 { return hex }
        }
        return ""
    }

    static func base32ToHex(_ s: String) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buf: UInt32 = 0
        var bits = 0
        var hex = ""
        for ch in s.uppercased() {
            guard let idx = alphabet.firstIndex(of: ch) else { return "" }
            buf = (buf << 5) | UInt32(idx)
            bits += 5
            while bits >= 8 {
                bits -= 8
                hex += String(format: "%02x", (buf >> UInt32(bits)) & 0xff)
            }
        }
        return hex
    }

    /// 公共 tracker 补 tr（加速找 peer）
    static func withTrackers(_ magnet: String) -> String {
        var m = magnet
        for tr in TRACKERS {
            let enc = tr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tr
            if !m.contains(enc) { m += "&tr=" + enc }
        }
        return m
    }

    // MARK: - HTTP 小工具（同步）

    private func getJSON(_ path: String) -> [String: Any]? {
        guard let url = URL(string: MagnetBridge.BASE + path) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        return sendJSON(req)
    }

    private func postJSON(_ path: String, _ body: String) -> [String: Any]? {
        guard let url = URL(string: MagnetBridge.BASE + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body.data(using: .utf8)
        return sendJSON(req)
    }

    private func sendJSON(_ req: URLRequest) -> [String: Any]? {
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any]? = nil
        URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            if let d = data, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { out = j }
        }.resume()
        _ = sem.wait(timeout: .now() + 8)
        return out
    }

    // MARK: - 下载主流程（XunleiManager worker 调 run；run 本身立即返回，后台线程跑）

    func run(_ t: XlTask) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            t.status = XunleiManager.PREPARING
            XunleiManager.shared.bump()
            // 1) add（node 桥可能刚启动，等最多 12s）
            let dir = XunleiManager.shared.downloadDir().path
            let bodyObj: [String: Any] = ["magnet": t.magnet, "dir": dir]
            let body = XunleiApi.toJSON(bodyObj)
            var id = ""
            for _ in 0..<12 {
                if t.cancel { return }
                if let j = self.postJSON("/magnet/add", body) {
                    if (j["ok"] as? Bool) == true {
                        id = (j["id"] as? String) ?? ""
                        if !id.isEmpty { break }
                    }
                    if let e = j["error"] as? String, !e.isEmpty, e != "no magnet" {
                        t.status = XunleiManager.FAILED
                        t.error = "磁力: \(e)"
                        XunleiManager.shared.bump()
                        return
                    }
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
            if id.isEmpty {
                t.status = XunleiManager.FAILED
                t.error = "磁力桥未就绪（Node 引擎未启动）"
                XunleiManager.shared.bump()
                return
            }
            t.magnetId = id
            // 2) 轮询状态
            let started = Date()
            var stalledSince: Date? = nil
            var lastDone: Int64 = -1
            while true {
                if t.cancel {
                    _ = self.getJSON("/magnet/remove?id=\(id)")
                    return
                }
                Thread.sleep(forTimeInterval: 1.0)
                guard let j = self.getJSON("/magnet/status?id=\(id)"), (j["ok"] as? Bool) == true else { continue }
                if let name = j["name"] as? String, !name.isEmpty { t.name = name }
                if let len = j["length"] as? NSNumber { t.size = len.int64Value }
                if let d = j["downloaded"] as? NSNumber { t.done = d.int64Value }
                if let s = j["speed"] as? NSNumber { t.speed = s.int64Value }
                // 1.2.47: 以管理器的 paused 为准（节点回报有延迟/失败时，不能把用户点的暂停又翻回 DOWNLOADING）
                let paused = (j["paused"] as? Bool) == true || t.paused
                let prog = (j["progress"] as? NSNumber)?.doubleValue ?? 0
                let done = (j["done"] as? Bool) == true || prog >= 1.0
                if let e = j["err"] as? String, !e.isEmpty {
                    t.status = XunleiManager.FAILED
                    t.error = "磁力: \(e)"
                    t.speed = 0
                    XunleiManager.shared.bump()
                    return
                }
                if done {
                    if t.size > 0 { t.done = t.size }
                    t.status = XunleiManager.DONE
                    t.doneAt = Int64(Date().timeIntervalSince1970 * 1000)
                    t.speed = 0
                    XunleiManager.shared.bump()
                    return
                }
                if paused {
                    t.status = XunleiManager.PAUSED
                    t.speed = 0
                } else if t.size > 0 {
                    t.status = XunleiManager.DOWNLOADING
                } else {
                    t.status = XunleiManager.PREPARING   // 还没拿到 metadata（解析磁力…）
                }
                XunleiManager.shared.bump()
                // metadata 迟迟拿不到 → 15 分钟判死
                if t.size <= 0 {
                    if Date().timeIntervalSince(started) > 900 {
                        t.status = XunleiManager.FAILED
                        t.error = "解析磁力超时（没找到节点）"
                        XunleiManager.shared.bump()
                        return
                    }
                } else if !paused {
                    // 有 metadata 但 10 分钟 0 进度也判死（避免僵尸任务占位）
                    if t.done == lastDone {
                        if stalledSince == nil { stalledSince = Date() }
                        if let ss = stalledSince, Date().timeIntervalSince(ss) > 600, t.done == 0 {
                            t.status = XunleiManager.FAILED
                            t.error = "磁力无进度（没找到节点）"
                            t.speed = 0
                            XunleiManager.shared.bump()
                            return
                        }
                    } else {
                        stalledSince = nil
                    }
                }
                lastDone = t.done
            }
        }
    }

    func pause(_ t: XlTask) {
        if !t.magnetId.isEmpty { _ = getJSON("/magnet/pause?id=\(t.magnetId)") }
    }

    func resume(_ t: XlTask) {
        if !t.magnetId.isEmpty { _ = getJSON("/magnet/resume?id=\(t.magnetId)") }
    }

    func remove(_ t: XlTask) {
        if !t.magnetId.isEmpty { _ = getJSON("/magnet/remove?id=\(t.magnetId)") }
    }
}
