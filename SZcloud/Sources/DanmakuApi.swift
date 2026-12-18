import Foundation

/// 弹幕搜索（影视项目 DanmakuApi 移植）：只打本机内置弹幕引擎（127.0.0.1:9322）。
/// 排序 = titleScore×1000 + 平台偏好（防「分析三体」这类衍生节目把真剧顶掉）。
enum DanmakuApi {
    private static let queue = DispatchQueue(label: "danmaku-api")
    private static var currentTask: URLSessionDataTask? = nil
    private static var requestSeq = 0
    private static let seqLock = NSLock()

    static func cancel() {
        seqLock.lock()
        requestSeq += 1
        seqLock.unlock()
        currentTask?.cancel()
        currentTask = nil
    }

    static func search(_ name: String, _ episode: String,
                       success: @escaping ([Danmaku]) -> Void,
                       error: @escaping (String) -> Void) {
        if name.isEmpty { DispatchQueue.main.async { error("没有片名") }; return }
        queue.async {
            searchSync(name, episode, attempt: 0, success: success, error: error)
        }
    }

    private static func searchSync(_ name: String, _ episode: String, attempt: Int,
                                   success: @escaping ([Danmaku]) -> Void,
                                   error: @escaping (String) -> Void) {
        let api = DanmakuSettings.apiUrl
        let urlStr = api
            .replacingOccurrences(of: "{name}", with: name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name)
            .replacingOccurrences(of: "{episode}", with: (episode.isEmpty ? "" : episode).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? episode)
        guard let url = URL(string: urlStr) else { DispatchQueue.main.async { error("接口地址非法") }; return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let sem = DispatchSemaphore(value: 0)
        var items: [Danmaku] = []
        var errMsg: String? = nil
        var failedConn = false
        let task = URLSession.shared.dataTask(with: req) { data, resp, e in
            defer { sem.signal() }
            if let e = e { failedConn = true; errMsg = e.localizedDescription; return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200, let data = data else { errMsg = "弹幕搜索 HTTP \(code)"; return }
            items = prefer(Danmaku.arrayFrom(String(data: data, encoding: .utf8) ?? ""), name)
        }
        currentTask = task
        task.resume()
        sem.wait()
        if failedConn {
            // 引擎可能还在启动（首次解压/Node 预热）→ 最多等 ~15 秒再放弃
            if attempt < 10 && !NodeEngine.isEngineListening() {
                Thread.sleep(forTimeInterval: 1.5)
                searchSync(name, episode, attempt: attempt + 1, success: success, error: error)
                return
            }
            DispatchQueue.main.async { error("弹幕引擎未就绪（\(errMsg ?? "")）") }
            return
        }
        if let m = errMsg { DispatchQueue.main.async { error(m) }; return }
        if !items.isEmpty { DanmakuLoader.prefetch(items[0].url, items[0].displayName) }
        DispatchQueue.main.async { success(items) }
    }

    // ---- 排序 ----

    private static let PREFER_HINTS = ["爱奇艺", "奇艺", "iqiyi", "优酷", "youku", "腾讯", "qq", "bilibili", "哔哩"]
    private static let DEMOTE_HINTS = ["咪咕", "migu", "芒果", "mgtv", "搜狐", "sohu", "风行", "pptv"]

    private static func prefer(_ items: [Danmaku], _ searchName: String) -> [Danmaku] {
        if items.count < 2 { return items }
        return items.sorted { rank($0, searchName) < rank($1, searchName) }
    }

    private static func rank(_ d: Danmaku, _ searchName: String) -> Int {
        let n = d.name.lowercased()
        var r = 100
        for (i, h) in PREFER_HINTS.enumerated() where n.contains(h.lowercased()) { r = i; break }
        for (i, h) in DEMOTE_HINTS.enumerated() where n.contains(h.lowercased()) { r += 30 + i; break }
        return titleScore(d.name, searchName) * 1000 + r
    }

    /// 候选名形如「三体(2023)【国产剧】from tencent - 【qq】三体_01」。
    /// 取 from 前、去掉 (年份)/【分类】 后的标题，与搜索名比较：0 精确 / 1 前缀 / 2 包含 / 3 无关
    private static func titleScore(_ name: String, _ searchName: String) -> Int {
        var t = name
        if let r = t.lowercased().range(of: "from ") {
            t = String(t[..<r.lowerBound])
        }
        t = t.replacingOccurrences(of: "[（(][^）)]*[）)]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "【[^】]*】", with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        let s = searchName.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return 2 }
        let tn = t.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression).lowercased()
        let sn = s.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression).lowercased()
        if tn == sn { return 0 }
        if tn.hasPrefix(sn) { return 1 }
        if tn.contains(sn) { return 2 }
        if sn.contains(tn) && tn.count >= 2 { return 2 }
        return 3
    }
}

/// 弹幕渐进加载（影视项目 DanmakuLoader 移植）：
/// 1) 本地缓存（24h）命中 → 直接读文件，秒出；
/// 2) 未命中 → 边下边解析，先写「头部文件」（约前 2 分钟）立刻上屏，完整包下完后再无缝替换；
/// 3) 同一地址的预取/播放共用同一个下载任务；4) 失败回退原始网络地址；缓存超 300MB 按最旧清理。
enum DanmakuLoader {
    private static let TTL: TimeInterval = 24 * 3600
    private static let CACHE_LIMIT: Int64 = 300 * 1024 * 1024
    private static let HEAD_ENTRIES = 2500
    private static let MIN_HEAD = 30
    private static let HEAD_MAX_TIME_MS = 120_000.0
    private static let HEAD_MAX_CHARS = 512 * 1024
    private static let dTag = try! NSRegularExpression(pattern: "<d\\s+p=\"([^\"]*)\"[^>]*>.*?</d>", options: [.dotMatchesLineSeparators])

    private final class Task {
        let url: String
        let dir: URL
        let full: URL
        let head: URL
        var started = false
        var headPosted = false
        var done = false
        var failed = false
        init(url: String, dir: URL, full: URL, head: URL) {
            self.url = url; self.dir = dir; self.full = full; self.head = head
        }
    }

    private static let lock = NSLock()
    private static var tasks: [String: Task] = [:]
    private static var generation = 0

    static func dir() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("danmaku")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func isOurDanmaku(_ url: String) -> Bool {
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return false }
        if url.contains("/proxy?") || url.contains("do=danmu") { return false }
        return url.contains("/api/v2/comment/") || url.contains(":9322/")
    }

    /// 加载弹幕源：命中缓存立即回调；否则下载（头部先回调，完整再回调）
    static func load(_ urlStr: String, cacheKey: String?, onSource: @escaping (URL) -> Void) {
        let url = urlStr
        if !isOurDanmaku(url) {
            if let u = URL(string: url) { DispatchQueue.main.async { onSource(u) } }
            return
        }
        lock.lock()
        generation += 1
        let gen = generation
        lock.unlock()
        let d = dir()
        let full = d.appendingPathComponent(md5(key(cacheKey, url)) + ".xml")
        if FileManager.default.fileExists(atPath: full.path), fresh(full) {
            DispatchQueue.main.async { onSource(full) }
            return
        }
        let t = taskFor(url, d, full)
        startIfNeeded(t)
        DispatchQueue.global().async {
            var headSet = false
            while true {
                lock.lock(); let g = generation; lock.unlock()
                if g != gen { return }
                if !headSet && t.headPosted && FileManager.default.fileExists(atPath: t.head.path) {
                    headSet = true
                    DispatchQueue.main.async { if gen == self.currentGen() { onSource(t.head) } }
                }
                if t.done {
                    let target: URL = FileManager.default.fileExists(atPath: t.full.path) ? t.full : (URL(string: t.url) ?? t.full)
                    DispatchQueue.main.async { if gen == self.currentGen() { onSource(target) } }
                    return
                }
                if t.failed {
                    if let u = URL(string: t.url) { DispatchQueue.main.async { if gen == self.currentGen() { onSource(u) } } }
                    return
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }

    private static func currentGen() -> Int { lock.lock(); defer { lock.unlock() }; return generation }

    static func prefetch(_ url: String, _ cacheKey: String?) {
        if !isOurDanmaku(url) { return }
        let d = dir()
        let full = d.appendingPathComponent(md5(key(cacheKey, url)) + ".xml")
        if FileManager.default.fileExists(atPath: full.path), fresh(full) { return }
        startIfNeeded(taskFor(url, d, full))
    }

    private static func key(_ cacheKey: String?, _ url: String) -> String {
        if let k = cacheKey, !k.isEmpty { return k }
        return url
    }

    private static func taskFor(_ url: String, _ dir: URL, _ full: URL) -> Task {
        lock.lock(); defer { lock.unlock() }
        if let t = tasks[url] { return t }
        let head = dir.appendingPathComponent(full.lastPathComponent.replacingOccurrences(of: ".xml", with: ".head.xml"))
        let t = Task(url: url, dir: dir, full: full, head: head)
        tasks[url] = t
        return t
    }

    private static func startIfNeeded(_ t: Task) {
        lock.lock()
        if t.started { lock.unlock(); return }
        t.started = true
        lock.unlock()
        DispatchQueue.global().async { download(t) }
    }

    private static func download(_ t: Task) {
        defer {
            lock.lock(); tasks.removeValue(forKey: t.url); lock.unlock()
        }
        guard let url = URL(string: t.url) else { t.failed = true; return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let streamer = HTTPStreamer()

        var all = Data()
        var pending = ""
        var head: [String] = []
        var headDone = false
        var sorted = true
        var lastT = -1.0
        var headWritten = false
        var scanned = 0
        var gotStatus = false
        do {
            let code = try streamer.run(req) { data in
                all.append(data)
                scanned += data.count
                if headWritten { return }
                pending += String(data: data, encoding: .utf8) ?? ""
                // 抽取完整 <d> 标签
                let ns = pending as NSString
                let matches = dTag.matches(in: pending, range: NSRange(location: 0, length: ns.length))
                var lastEnd = 0
                for m in matches {
                    lastEnd = m.range.location + m.range.length
                    let p = ns.substring(with: m.range(at: 1))
                    let tstr = p.split(separator: ",").first.map(String.init) ?? p
                    if let seconds = Double(tstr) {
                        if seconds + 0.5 < lastT { sorted = false }
                        lastT = max(lastT, seconds)
                        if seconds * 1000.0 <= HEAD_MAX_TIME_MS {
                            if head.count < HEAD_ENTRIES { head.append(ns.substring(with: m.range)) }
                        } else if sorted {
                            headDone = true
                        }
                    }
                }
                if lastEnd > 0 { pending = ns.substring(from: lastEnd) }
                let cap = head.count >= HEAD_ENTRIES || scanned > HEAD_MAX_CHARS
                if headDone || cap {
                    headWritten = true
                    if head.count >= MIN_HEAD {
                        writeFile(t.head, buildXml(head).data(using: .utf8) ?? Data())
                        t.headPosted = true
                    }
                }
            }
            gotStatus = (code == 200)
        } catch {
            t.failed = true
            return
        }
        if !gotStatus || all.isEmpty { t.failed = true; return }
        writeFile(t.full, all)
        t.done = true
        prune(t.dir)
    }

    private static func buildXml(_ items: [String]) -> String {
        var sb = "<?xml version=\"1.0\" ?>\n<i>\n"
        for it in items { sb += it + "\n" }
        sb += "</i>\n"
        return sb
    }

    private static func fresh(_ f: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
              let mdate = attrs[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(mdate) < TTL
    }

    private static func writeFile(_ file: URL, _ data: Data) {
        let tmp = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".tmp")
        do {
            try data.write(to: tmp)
            if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
            try? FileManager.default.moveItem(at: tmp, to: file)
        } catch { }
    }

    private static func prune(_ dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var total: Int64 = 0
        var list: [(URL, Int64, Date)] = []
        let now = Date()
        for f in files {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path) else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mdate = (attrs[.modificationDate] as? Date) ?? now
            if f.lastPathComponent.hasSuffix(".head.xml") && now.timeIntervalSince(mdate) > 86400 {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            total += size
            list.append((f, size, mdate))
        }
        if total <= CACHE_LIMIT { return }
        list.sort { $0.2 < $1.2 }
        for (f, size, _) in list {
            if total <= CACHE_LIMIT { break }
            if (try? FileManager.default.removeItem(at: f)) != nil { total -= size }
        }
    }

    private static func md5(_ s: String) -> String {
        var md = MD5()
        md.update(Array(s.utf8))
        return md.hex()
    }
}
