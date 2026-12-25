import Foundation

/// 百度网盘 API（与安卓 BaiduApi.java 1:1 对齐）
enum BaiduApi {
    static let UA_WEB_DESKTOP = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36"
    static let UA_WEB_IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Mobile/15E148 Safari/604.1"
    /// 1.2.29: native 账号密码登录的会话是「app 会话」——服务器要求移动 UA：
    /// Chrome UA 打 gettemplatevariable/quota 会 errno -6（用户未登录）。WebView 网页登录照旧用桌面 UA。
    static var UA_WEB: String { Prefs.nativeLogin ? UA_WEB_IPHONE : UA_WEB_DESKTOP }
    static let UA_DL = "netdisk;P2SP;2.2.111.108;netdisk;13.21.7;25060RK16C;android-android;15;JSbridge4.4.0;jointBridge;1.1.0;"

    static var cookie: String = ""

    // 全局 API 最小间隔 900ms + 随机抖动
    private static let throttleLock = NSLock()
    private static var lastApi: TimeInterval = 0
    static func apiThrottle() {
        throttleLock.lock()
        defer { throttleLock.unlock() }
        let gap = 0.9 + Double(Int.random(in: 0..<700)) / 1000.0
        let d = Date().timeIntervalSince1970 - lastApi
        if d < gap { Thread.sleep(forTimeInterval: gap - d) }
        lastApi = Date().timeIntervalSince1970
    }

    // 1.2.19: 轻节流（BaiduSign 签名链 locatedownload/SAPI 专用；官方 App 同款节奏，
    // 不要把 resolve 的 2-4 个请求憋在 900-1600ms 全局节流里 → 加速「标记通用路线→真开下」）
    private static var lastLight: TimeInterval = 0
    static func apiThrottleLight() {
        throttleLock.lock()
        defer { throttleLock.unlock() }
        let gap = 0.12 + Double(Int.random(in: 0..<150)) / 1000.0
        let d = Date().timeIntervalSince1970 - lastLight
        if d < gap { Thread.sleep(forTimeInterval: gap - d) }
        lastLight = Date().timeIntervalSince1970
    }

    struct Resp {
        let code: Int
        let body: String
    }

    // MARK: - 基础 HTTP（同步）

    static func http(_ method: String, _ urlStr: String, ua: String, referer: String? = nil,
                     postBody: String? = nil, timeout: TimeInterval = 30) throws -> Resp {
        guard let url = URL(string: urlStr) else { throw IOException("URL 非法: \(urlStr.prefix(80))") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let referer = referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let postBody = postBody {
            req.httpBody = postBody.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return try sendSync(req)
    }

    /// 二进制体 POST（superfile2 分片用）
    static func httpBin(_ urlStr: String, ua: String, body: Data, timeout: TimeInterval = 180) throws -> Resp {
        guard let url = URL(string: urlStr) else { throw IOException("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        return try sendSync(req)
    }

    private static func sendSync(_ req: URLRequest) throws -> Resp {
        let sem = DispatchSemaphore(value: 0)
        var out = Resp(code: -1, body: "")
        var err: Error?
        let task = URLSession.shared.dataTask(with: req) { data, resp, e in
            defer { sem.signal() }
            if let e = e { err = e; return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            out = Resp(code: code, body: data.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }
        task.resume()
        sem.wait()
        if let err = err { throw err }
        return out
    }

    // MARK: - JSON helpers

    static func jdict(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: s.data(using: .utf8) ?? Data())) as? [String: Any]
    }
    static func jdict(_ any: Any?) -> [String: Any]? { any as? [String: Any] }
    static func jarr(_ any: Any?) -> [Any]? { any as? [Any] }
    static func s(_ o: [String: Any]?, _ k: String) -> String {
        guard let v = o?[k] else { return "" }
        if let str = v as? String { return str }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }
    static func i(_ o: [String: Any]?, _ k: String, _ def: Int = 0) -> Int {
        guard let v = o?[k] else { return def }
        if let n = v as? NSNumber { return n.intValue }
        if let str = v as? String { return Int(str) ?? def }
        return def
    }
    static func l(_ o: [String: Any]?, _ k: String, _ def: Int64 = 0) -> Int64 {
        guard let v = o?[k] else { return def }
        if let n = v as? NSNumber { return n.int64Value }
        if let str = v as? String { return Int64(str) ?? def }
        return def
    }
    static func b(_ o: [String: Any]?, _ k: String) -> Bool {
        guard let v = o?[k] else { return false }
        if let n = v as? NSNumber { return n.boolValue }
        if let str = v as? String { return str == "1" || str == "true" }
        return false
    }

    // MARK: - 文件列表

    static func quotePath(_ p: String) -> String {
        let enc = p.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? p
        return enc.replacingOccurrences(of: "+", with: "%20")
    }

    static func listDir(_ dir: String) throws -> [BFile] {
        apiThrottle()
        let u = "https://pan.baidu.com/api/list?dir=" + quotePath(dir) + "&order=time&desc=1&num=200&channel=chunlei&clienttype=0&web=1&app_id=250528"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/")
        guard let j = jdict(r.body) else { throw IOException("目录响应异常 (HTTP \(r.code))") }
        let errno = i(j, "errno", -1)
        if errno != 0 { throw IOException("百度返回 errno=\(errno)（Cookie 可能失效）") }
        var out: [BFile] = []
        if let arr = jarr(j["list"]) {
            for it in arr { if let o = jdict(it) { out.append(parseFile(o)) } }
        }
        return out
    }

    /// dlna 多媒体通道直链（csl=0 满速，原画质）
    static func mediaInfo(_ p: String) throws -> String {
        apiThrottle()
        let u = "https://pan.baidu.com/api/mediainfo?type=M3U8_FLV_264_480&path=" + quotePath(p)
            + "&clienttype=80&channel=android_12_PD2055_bd-netdisk_1042592e&origin=dlna&check_blue=1"
            + "&app_id=250528&devuid=&network_type=wifi&version=12.11.9"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/disk/main")
        guard let j = jdict(r.body) else { throw IOException("mediainfo 响应异常 (HTTP \(r.code))") }
        var dlink = s(jdict(j["info"]), "dlink")
        if dlink.isEmpty { throw IOException("mediainfo 无 dlink (errno=\(i(j, "errno", -1)))") }
        if !dlink.contains("origin=dlna") { dlink += (dlink.contains("?") ? "&" : "?") + "origin=dlna" }
        return dlink
    }

    static func getBdstoken() throws -> String {
        apiThrottle()
        let r = try http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22bdstoken%22%5D",
                         ua: UA_WEB, referer: "https://pan.baidu.com/")
        guard let j = jdict(r.body), let res = jdict(j["result"]) else { throw IOException("bdstoken 解析失败") }
        let tok = s(res, "bdstoken")
        if tok.isEmpty { throw IOException("拿不到 bdstoken") }
        return tok
    }

    static func fileManager(_ opera: String, _ bdstoken: String, _ formBody: String) throws -> [String: Any] {
        try fileManagerEx(opera, bdstoken, formBody, "1", "fail")
    }

    static func fileManagerEx(_ opera: String, _ bdstoken: String, _ formBody: String,
                              _ async: String, _ onnest: String) throws -> [String: Any] {
        apiThrottle()
        let u = "https://pan.baidu.com/api/filemanager?opera=\(opera)&channel=chunlei&clienttype=0&web=1&app_id=250528&async=\(async)&onnest=\(onnest)&bdstoken=\(enc(bdstoken))"
        let r = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/", postBody: formBody)
        guard let out = jdict(r.body) else { throw IOException("filemanager 响应异常") }
        let e = i(out, "errno", 0)
        if e != 0 {
            let m = s(out, "show_msg")
            throw IOException("filemanager \(opera) errno=\(e)\(errHint(e))" + (m.isEmpty ? "" : " \(m)"))
        }
        return out
    }

    static func errHint(_ e: Int) -> String {
        switch e {
        case -6: return "（Cookie 已失效）"
        case -7: return "（名称非法）"
        case -8: return "（已存在同名文件）"
        case 31061: return "（已存在同名文件）"
        case 31066: return "（文件不存在）"
        default: return ""
        }
    }

    static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    /// 网盘内复制（zip → .mp4 改名伪装走 dlna），返回副本路径
    static func copyFile(_ srcPath: String, _ destDir: String, _ newName: String) throws -> String {
        let tok = try getBdstoken()
        let fl: [[String: Any]] = [["path": srcPath, "dest": destDir, "newname": newName]]
        let data = try JSONSerialization.data(withJSONObject: fl)
        let arrStr = String(data: data, encoding: .utf8) ?? "[]"
        let out = try fileManager("copy", tok, "filelist=" + enc(arrStr))
        if let info = jarr(out["info"]), let m = jdict(info.first) {
            let tp = s(m, "to_path")
            if !tp.isEmpty { return tp }
            let e = i(m, "errno", 0)
            if e != 0 { throw IOException("copy errno=\(e)") }
        }
        throw IOException("copy 响应异常")
    }

    static func deleteFile(_ p: String) throws {
        try deleteFiles([p])
    }

    static func deleteFiles(_ paths: [String]) throws {
        let tok = try getBdstoken()
        let data = try JSONSerialization.data(withJSONObject: paths)
        let arrStr = String(data: data, encoding: .utf8) ?? "[]"
        _ = try fileManager("delete", tok, "filelist=" + enc(arrStr))
    }

    static func mkdir(_ path: String) throws {
        let tok = try getBdstoken()
        apiThrottle()
        let u = "https://pan.baidu.com/api/create?a=commit&channel=chunlei&web=1&app_id=250528&clienttype=0&bdstoken=" + enc(tok)
        let form = "path=" + enc(path) + "&isdir=1&block_list=%5B%5D&size=0"
        let r = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/", postBody: form)
        guard let j = jdict(r.body) else { throw IOException("mkdir 响应异常 (HTTP \(r.code))") }
        let e = i(j, "errno", 0)
        if e != 0 { throw IOException("mkdir errno=\(e)\(errHint(e))") }
    }

    static func renameFile(_ fsId: Int64, _ path: String, _ newName: String) throws {
        let tok = try getBdstoken()
        let fl: [[String: Any]] = [["id": fsId, "path": path, "newname": newName]]
        let data = try JSONSerialization.data(withJSONObject: fl)
        let arrStr = String(data: data, encoding: .utf8) ?? "[]"
        _ = try fileManagerEx("rename", tok, "filelist=" + enc(arrStr), "0", "rename")
    }

    static func transferFiles(_ opera: String, _ items: [BFile], _ destDir: String) throws {
        let tok = try getBdstoken()
        let dest = destDir.hasSuffix("/") ? destDir : destDir + "/"
        var fl: [[String: Any]] = []
        for f in items { fl.append(["path": f.path, "dest": dest, "newname": f.name]) }
        let data = try JSONSerialization.data(withJSONObject: fl)
        let arrStr = String(data: data, encoding: .utf8) ?? "[]"
        _ = try fileManagerEx(opera, tok, "filelist=" + enc(arrStr), "1", "fail")
    }

    static func shareFiles(_ fsIds: [Int64]) throws -> String {
        let tok = try getBdstoken()
        apiThrottle()
        let u = "https://pan.baidu.com/share/set?channel=chunlei&clienttype=0&web=1&app_id=250528&bdstoken=" + enc(tok)
        let idsStr = "[" + fsIds.map { String($0) }.joined(separator: ",") + "]"
        let form = "schannel=4&channel=chunlei&web=1&app_id=250528&period=0&expire_time=&pwd=&public=1&fid_list=" + enc(idsStr)
        let r = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/", postBody: form)
        guard let j = jdict(r.body) else { throw IOException("分享响应异常 (HTTP \(r.code))") }
        let e = i(j, "errno", 0)
        if e != 0 {
            var m = s(j, "show_msg")
            if m.isEmpty { m = "errno=\(e)" }
            throw IOException("分享失败：\(m)")
        }
        var link = s(j, "link")
        if link.isEmpty { link = s(j, "shorturl") }
        if link.isEmpty { throw IOException("分享成功但未返回链接") }
        return link
    }

    static func fileMd5(_ fsId: Int64) throws -> String {
        apiThrottle()
        let u = "https://pan.baidu.com/api/filemetas?dlink=0&fsids=%5B\(fsId)%5D&clienttype=0&app_id=250528&web=1"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/")
        guard let j = jdict(r.body), let info = jarr(j["info"]), let o = jdict(info.first) else {
            throw IOException("filemetas 解析失败")
        }
        return s(o, "md5")
    }

    static func searchAll(_ key: String) throws -> [BFile] {
        apiThrottle()
        let u = "https://pan.baidu.com/api/search?channel=chunlei&clienttype=0&web=1&app_id=250528&recursion=1&dir=%2F&num=200&key=" + enc(key)
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/")
        guard let j = jdict(r.body) else { throw IOException("搜索响应异常") }
        let errno = i(j, "errno", -1)
        if errno != 0 { throw IOException("搜索 errno=\(errno)") }
        var out: [BFile] = []
        if let arr = jarr(j["list"]) {
            for it in arr { if let o = jdict(it) { out.append(parseFile(o)) } }
        }
        return out
    }

    static func parseFile(_ o: [String: Any]) -> BFile {
        var f = BFile()
        f.name = s(o, "server_filename")
        f.path = s(o, "path")
        f.isDir = i(o, "isdir", 0) == 1
        f.size = l(o, "size", 0)
        f.mtime = l(o, "server_mtime", 0)
        f.fsId = l(o, "fs_id", 0)
        return f
    }

    // MARK: - 上传（precreate → locateupload → superfile2 逐片 → create?a=commit）

    struct UploadCb {
        var onProgress: (Int64, Int64) -> Void
        var canceled: () -> Bool
    }

    /// 上传一个文件到 dirPath（4MB 分片串行，单连接）。返回 fs_id；命中秒传直接返回
    static func uploadFile(_ src: UploadSource, _ dirPath: String, _ cb: UploadCb?) throws -> Int64 {
        if src.size <= 0 { throw IOException("不支持上传空文件") }
        let tok = try getBdstoken()
        let path = (dirPath == "/" || dirPath.isEmpty ? "/" : dirPath + "/") + src.name
        let CH: Int64 = 4 * 1024 * 1024
        let count = Int(max(1, (src.size + CH - 1) / CH))

        // 一遍流式计算：各 4MB 分片 md5 + 整文件 md5 + 前 256KB md5
        var blockMd5: [String] = []
        let contentMd5: String
        let sliceMd5: String
        var all = MD5()
        var first = MD5()
        do {
            let input = try src.open()
            defer { input.close() }
            var read: Int64 = 0
            let bufSize = 65536
            var buf = [UInt8](repeating: 0, count: bufSize)
            while true {
                var sl = MD5()
                var inSlice: Int64 = 0
                while inSlice < CH {
                    let want = Int(min(Int64(bufSize), CH - inSlice))
                    let n = input.read(&buf, maxLength: want)
                    if n <= 0 { break }
                    sl.update(buf, 0, n)
                    all.update(buf, 0, n)
                    if read < 256 * 1024 {
                        let take = Int(min(Int64(n), 256 * 1024 - read))
                        first.update(buf, 0, take)
                    }
                    read += Int64(n)
                    inSlice += Int64(n)
                    if cb?.canceled() == true { throw IOException("已取消") }
                }
                if inSlice == 0 { break }
                blockMd5.append(sl.hex())
                if inSlice < CH { break }
            }
        } catch let e as IOException { throw e } catch {
            throw IOException("计算 md5 失败: \(error.localizedDescription)")
        }
        if blockMd5.count != count { throw IOException("分片计数异常") }
        contentMd5 = all.hex()
        sliceMd5 = first.hex()

        let params = "channel=chunlei&web=1&app_id=250528&clienttype=0&bdstoken=" + enc(tok)
        let ua = BaiduSign.appUa()
        let blockJson = "[" + blockMd5.map { "\"\($0)\"" }.joined(separator: ",") + "]"

        // 1) precreate
        apiThrottle()
        let preBody = "path=" + enc(path) + "&isdir=0&size=\(src.size)&autoinit=1&rtype=0"
            + "&block_list=" + enc(blockJson) + "&content-md5=\(contentMd5)&slice-md5=\(sliceMd5)"
        let r = try http("POST", "https://pan.baidu.com/api/precreate?" + params, ua: ua,
                         referer: "https://pan.baidu.com/disk/main", postBody: preBody)
        guard let pre = jdict(r.body) else { throw IOException("precreate 响应异常 (HTTP \(r.code))") }
        let pe = i(pre, "errno", 0)
        if pe != 0 { throw IOException("precreate errno=\(pe)\(errHint(pe))") }
        if i(pre, "return_type", 0) == 2 {
            cb?.onProgress(src.size, src.size)
            if let info = jdict(pre["info"]) { return l(info, "fs_id", 0) }
            return 0
        }
        let uploadid = s(pre, "uploadid")
        if uploadid.isEmpty { throw IOException("未创建上传任务") }
        let needed = jarr(pre["block_list"]) ?? []

        if !needed.isEmpty {
            // 2) locateupload 取上传节点（只认 https + *.pcs.baidu.com）
            apiThrottle()
            var lq = "https://d.pcs.baidu.com/rest/2.0/pcs/file?" + params + "&method=locateupload&upload_version=2.0"
            let sign = s(pre, "uploadsign")
            if !sign.isEmpty { lq += "&uploadsign=" + enc(sign) }
            let lr = try http("GET", lq, ua: ua)
            var servers: [String] = []
            if let lj = jdict(lr.body) {
                for key in ["servers", "bak_servers"] {
                    guard let arr = jarr(lj[key]) else { continue }
                    for it in arr {
                        guard let o = jdict(it) else { continue }
                        let srv = s(o, "server")
                        if let u = URL(string: srv), let host = u.host, u.scheme == "https", host.hasSuffix(".pcs.baidu.com") {
                            let bstr = "https://" + host
                            if !servers.contains(bstr) { servers.append(bstr) }
                        }
                    }
                }
                let host = s(lj, "host")
                if servers.isEmpty && host.hasSuffix(".pcs.baidu.com") { servers.append("https://" + host) }
            }
            if servers.isEmpty { throw IOException("没有可用的上传节点") }
            var sent: Int64 = 0
            for it in needed {
                if cb?.canceled() == true { throw IOException("已取消") }
                let idx = (it as? NSNumber)?.intValue ?? -1
                if idx < 0 || idx >= count { throw IOException("分段序号无效: \(idx)") }
                let start = Int64(idx) * CH
                let len = Int(min(CH, src.size - start))
                let slice = try src.readSlice(start: start, len: len)
                let upUrl = servers[0] + "/rest/2.0/pcs/superfile2?" + params
                    + "&method=upload&type=tmpfile&path=" + enc(path)
                    + "&uploadid=" + enc(uploadid) + "&partseq=\(idx)"
                let ur = try httpBin(upUrl, ua: ua, body: slice)
                let got = s(jdict(ur.body), "md5")
                if got.lowercased() != blockMd5[idx].lowercased() {
                    throw IOException("分片上传校验失败 (HTTP \(ur.code))")
                }
                sent += Int64(slice.count)
                cb?.onProgress(sent, src.size)
                Thread.sleep(forTimeInterval: 0.2 + Double(Int.random(in: 0..<300)) / 1000.0)
            }
        }

        // 3) commit 合并
        apiThrottle()
        let cBody = "path=" + enc(path) + "&isdir=0&size=\(src.size)"
            + "&uploadid=" + enc(uploadid)
            + "&block_list=" + enc(blockJson)
            + "&rtype=0&local_mtime=\(Int64(Date().timeIntervalSince1970))"
        let cr = try http("POST", "https://pan.baidu.com/api/create?a=commit&" + params, ua: ua,
                          referer: "https://pan.baidu.com/disk/main", postBody: cBody)
        guard let cj = jdict(cr.body) else { throw IOException("commit 响应异常 (HTTP \(cr.code))") }
        let ce = i(cj, "errno", 0)
        if ce != 0 { throw IOException("commit errno=\(ce)\(errHint(ce))") }
        return l(cj, "fs_id", 0)
    }

    // MARK: - 普通通道直链 / 最近文件 / 资产 / 配额 / 账号

    static func fileMetasDlink(_ fsId: Int64) throws -> String {
        let tok = try getBdstoken()
        apiThrottle()
        let u = "https://pan.baidu.com/api/filemetas?dlink=1&fsids=%5B\(fsId)%5D&bdstoken=" + enc(tok) + "&clienttype=0&app_id=250528&web=1"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/")
        guard let j = jdict(r.body) else { throw IOException("filemetas 解析失败") }
        var dlink = ""
        if let info = jarr(j["info"]), let o = jdict(info.first) { dlink = s(o, "dlink") }
        if dlink.isEmpty { throw IOException("filemetas 无 dlink (errno=\(i(j, "errno", -1)))") }
        return dlink
    }

    static func md5Hex(_ str: String) -> String {
        var md = MD5()
        md.update(Array(str.utf8))
        return md.hex()
    }

    /// 最近文件（App 接口 /recent/list）
    static func recentFiles() throws -> [BFile] {
        apiThrottle()
        let r0 = try http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22uk%22%5D", ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
        guard let j0 = jdict(r0.body), let res = jdict(j0["result"]) else { throw IOException("取 uk 失败") }
        let uk = s(res, "uk")
        if uk.isEmpty { throw IOException("取 uk 失败") }
        let ts = Int64(Date().timeIntervalSince1970)
        let sign = md5Hex(uk + "_" + String(ts) + "_2_7c62ebfa")
        apiThrottle()
        let u = "https://pan.baidu.com/recent/list?new_recent_preview=2&recent_checksign=" + sign + "&timestamp=\(ts)&need_detail=1"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/disk/main")
        guard let j = jdict(r.body) else { throw IOException("最近文件响应异常") }
        let errno = i(j, "errno", -1)
        if errno != 0 { throw IOException("最近文件 errno=\(errno)") }
        var out: [BFile] = []
        if let list = jarr(j["list"]) {
            for it in list {
                guard let o = jdict(it), let det = jarr(o["detail"]) else { continue }
                for dAny in det {
                    guard let d = jdict(dAny) else { continue }
                    var f = BFile()
                    f.name = s(d, "server_filename")
                    f.path = s(d, "path")
                    f.isDir = s(d, "isdir") == "1"
                    f.size = l(d, "size", 0)
                    f.mtime = l(d, "server_mtime", 0)
                    f.fsId = l(d, "fs_id", 0)
                    out.append(f)
                }
            }
        }
        return out
    }

    struct Asset {
        let name: String
        let count: Int
        let expireEnd: Int64
        let status: String
    }

    /// 我的资产（rest/2.0/membership/user?method=assets）
    static func getAssets() throws -> [Asset] {
        apiThrottle()
        let u = "https://pan.baidu.com/rest/2.0/membership/user?method=assets&flag=1&channel=&clienttype=5&app_id=250528&web=1&clientinfo=wap"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/wap/vip/assets", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("assets 解析失败") }
        if i(j, "error_code", 0) != 0 { throw IOException("assets errno=\(i(j, "error_code", -1))") }
        var out: [Asset] = []
        if let arr = jarr(j["privilege"]) {
            for it in arr {
                guard let o = jdict(it) else { continue }
                out.append(Asset(name: s(o, "name"), count: i(o, "count", 1),
                                 expireEnd: l(o, "expire_end", 0), status: s(o, "status")))
            }
        }
        return out
    }

    /// 使用极速下载券（官方 freqctrl consume）：成功返回 (timestamp, token)
    static func consumeSpeedTicket() throws -> [String] {
        apiThrottle()
        var vip = "0"
        do {
            let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
            let ru = try http("GET", "https://pan.baidu.com/rest/2.0/xpan/nas?method=uinfo&app_id=250528&clienttype=1&bdstoken=" + BaiduSign.md5Hex(bduss),
                              ua: UA_WEB, referer: "https://pan.baidu.com/disk/main", timeout: 20)
            if let j = jdict(ru.body) {
                let v = s(j, "vip_type")
                if !v.isEmpty { vip = v }
            }
        } catch { }
        apiThrottle()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let r = try http("POST", "https://pan.baidu.com/rest/2.0/membership/speeds/freqctrl?method=consume",
                         ua: BaiduSign.appUa(), referer: "https://pan.baidu.com/disk/main",
                         postBody: "vip_type=" + enc(vip) + "&bdstoken=" + BaiduSign.md5Hex(bduss), timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("加速券响应异常 (HTTP \(r.code))") }
        let ec = i(j, "error_code", 0)
        if ec != 0 {
            let m = s(j, "error_msg")
            throw IOException("使用加速券失败 (\(ec))" + (m.isEmpty ? "" : "：\(m)"))
        }
        let token = s(j, "token")
        if token.isEmpty { throw IOException("加速券响应异常 (HTTP \(r.code))") }
        return [s(j, "timestamp"), token]
    }

    /// 下载提速特权查询（官方 priviledge?method=querydownload，试用/券混合队列）
    /// → (count, priviledge_id, source_type, duration)；无可用返回 nil
    static func queryDownloadPrivilege() throws -> (Int, String, String, Int)? {
        apiThrottle()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let u = "https://pan.baidu.com/rest/2.0/membership/priviledge?method=querydownload&need_speeding_up=1&app_id=250528&clienttype=1&bdstoken="
            + BaiduSign.md5Hex(bduss)
        let r = try http("POST", u, ua: BaiduSign.appUa(), referer: "https://pan.baidu.com/disk/main", postBody: "", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("加速特权查询异常 (HTTP \(r.code))") }
        guard let np = jdict(j["next_priviledge"]), i(j, "count", 0) > 0 else { return nil }
        return (i(j, "count", 0), s(np, "priviledge_id"), s(np, "source_type"), i(np, "duration", 0))
    }

    /// 消费下载提速特权（type=source_type：10=游戏券 16=看广告试用）→ speed_ret.duration（秒）。
    /// ⚠ freqctrl consume 只认游戏券额度，对广告试用券返回 200 但既不扣券也不开窗（假加速）——统一走本链。
    static func consumePrivilege(_ id: String, _ type: String) throws -> Int {
        apiThrottle()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let u = "https://pan.baidu.com/rest/2.0/membership/priviledge?method=consume&type=\(type)&priviledge_id=\(id)&app_id=250528&clienttype=1&bdstoken="
            + BaiduSign.md5Hex(bduss)
        let r = try http("POST", u, ua: BaiduSign.appUa(), referer: "https://pan.baidu.com/disk/main", postBody: "", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("使用响应异常 (HTTP \(r.code))") }
        guard let sr = jdict(j["speed_ret"]) else {
            let ec = i(j, "error_code", -1)
            let m = s(j, "error_msg")
            throw IOException("使用失败 (\(ec))" + (m.isEmpty ? "" : "：\(m)"))
        }
        return i(sr, "duration", 0)
    }

    // ===== 每日免费试用（看广告试用自领：pcs/adv 自签，见交接 §10~§12）=====
    // 签名 s = <ts>:md5(adVideoSK + ts + adVideoPosId)（BDNCAdVideoBaseRequest.requestSign 逆出）
    // 不加 apiThrottle：调用方以 350~400ms 间隔连打（上一会话实测安全）
    static let TRIAL_SIDS: [Int] = [10035, 10047, 10048, 10050]
    static let TRIAL_NAMES = ["30秒试用", "60秒试用", "60秒试用", "10秒下载券"]
    static let TRIAL_DURS: [Int] = [30, 60, 60, 10]
    private static let ADV_SK = "lo1ax90tsjipbg182sgszfvxzam6zkjx"
    private static let ADV_POS = "1551078200896"
    private static let ADV_UA = "netdisk;13.40.0;iPhone14ProMax;iOS-16.2;JSbridge4.4.0;jointBridge;1.1.0;"
    private static let ADV_TPL = "/rest/2.0/pcs/adv?m=config&ov=16.2&idfa=00000000-0000-0000-0000-000000000000&proid=35&ct=2&mod=iPhone14ProMax&zid=dxDYsH_rwcF9bhCQ5Dn16R5Bt4tgSCYb12W6s09bBQvm2KbeyDKdL5pL17MgefdLWLlzAbuvBTq_K0fQvAzzCSw&cuid=F6006EDFEC05ACCA3D8498E6041FE10EC2671E561FLLSBKJTSN&d=iphone&ver=13.40.0&s=0%3A0&ot=1&ext=%5B%0A%20%20%7B%0A%20%20%20%20%22k%22%20%3A%20%22screen_direction%22%2C%0A%20%20%20%20%22v%22%20%3A%200%0A%20%20%7D%2C%0A%20%20%7B%0A%20%20%20%20%22k%22%20%3A%20%22idfa_md5%22%2C%0A%20%20%20%20%22v%22%20%3A%20%229f89c84a559f573636a47ff8daed0d33%22%0A%20%20%7D%0A%5D&ua=netdisk%3B13.40.0%3BiPhone14ProMax%3Bios-iphone%3B16.2%3Bzh_CN&nt=1&pid=1551078200896&uk="
    private static var advUk = ""

    private static func advUrl(_ method: String, _ extraQuery: String = "") throws -> String {
        if advUk.isEmpty {
            apiThrottle()
            let r = try http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22uk%22%5D",
                             ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
            if let j = jdict(r.body), let res = jdict(j["result"]) { advUk = s(res, "uk") }
            if advUk.isEmpty { throw IOException("取 uk 失败") }
        }
        let ts = Int64(Date().timeIntervalSince1970)
        let sign = "\(ts):" + md5Hex(ADV_SK + String(ts) + ADV_POS)
        var p = ADV_TPL.replacingOccurrences(of: "[&?]s=[^&]+", with: "&s=" + enc(sign), options: .regularExpression)
        p = p.replacingOccurrences(of: "[?&]m=[a-z]+", with: "?m=" + method, options: .regularExpression)
        return "https://pan.baidu.com" + p + extraQuery
    }

    /// 每日试用剩余资格（GET pcs/adv?m=leftover&sid=）→ (remain, received)
    static func advLeftover(_ sid: Int) throws -> (Int, Int) {
        let r = try http("GET", try advUrl("leftover", "&sid=\(sid)"), ua: ADV_UA,
                         referer: "https://pan.baidu.com/", timeout: 20)
        guard let j = jdict(r.body), let tc = jdict(j["task_count"]) else { throw IOException("试用额度解析失败") }
        return (i(tc, "remain_step_cnt", 0), i(tc, "received_step_cnt", 0))
    }

    /// 领取一次试用（自造 ad JSON 打 POST pcs/adv?m=callback）→ err_code（0=成功，31402=今日超限）
    static func advCallback(_ sid: Int) throws -> Int {
        let ad = "[{\"da_type\":103,\"da_ext1\":0,\"origin_time\":\(Int64(Date().timeIntervalSince1970 * 1000))}]"
        let r = try http("POST", try advUrl("callback"), ua: ADV_UA, referer: "https://pan.baidu.com/",
                         postBody: "sid=\(sid)&ad=" + enc(ad), timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("试用领取响应异常 (HTTP \(r.code))") }
        return i(j, "err_code", -1)
    }

    // ===== 分享链接（shorturlinfo → verify → list → transfer；12-20 实测）=====
    static func httpCk(_ method: String, _ urlStr: String, ua: String, referer: String? = nil,
                       postBody: String? = nil, timeout: TimeInterval = 30, cookieOverride: String) throws -> Resp {
        guard let url = URL(string: urlStr) else { throw IOException("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        if !cookieOverride.isEmpty { req.setValue(cookieOverride, forHTTPHeaderField: "Cookie") }
        if let referer = referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let postBody = postBody {
            req.httpBody = postBody.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return try sendSync(req)
    }

    struct ShareFile {
        let name: String
        let size: Int64
        let isDir: Bool
        let fsId: Int64
        let path: String
        let mtime: Int64
    }

    /// shorturlinfo：surl（带前导1）→ (shareid, uk, errno)；errno -9 = 需要提取码
    static func shareInfo(_ surl: String) throws -> (String, String, Int) {
        apiThrottleLight()
        let u = "https://pan.baidu.com/api/shorturlinfo?shorturl=" + enc(surl) + "&web=1&app_id=250528&channel=chunlei&clienttype=0"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("share info 解析失败") }
        return (s(j, "shareid"), s(j, "uk"), i(j, "errno", -1))
    }

    /// share/verify（surl 去前导1；bioc=1）→ randsk（原样 urlencode 串）
    static func shareVerify(_ surlNo1: String, _ pwd: String) throws -> String {
        apiThrottleLight()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let u = "https://pan.baidu.com/share/verify?t=\(Int64(Date().timeIntervalSince1970 * 1000))&bioc=1&surl=" + enc(surlNo1)
            + "&channel=chunlei&web=1&app_id=250528&bdstoken=" + BaiduSign.md5Hex(bduss) + "&clienttype=0"
        let r = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/",
                         postBody: "pwd=" + enc(pwd) + "&vcode=&vcode_str=", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("verify 响应异常") }
        let ec = i(j, "errno", -1)
        if ec != 0 { throw IOException("提取码校验失败 (errno \(ec))") }
        let rs = s(j, "randsk")
        if rs.isEmpty { throw IOException("verify 无 randsk") }
        return rs
    }

    /// share/list（modern：shorturl + root/view_mode + web=5；dir 空 = 分享根）→ 文件列表；randsk 可空
    static func shareList(_ surlNo1: String, _ randsk: String, _ dir: String) throws -> [ShareFile] {
        apiThrottleLight()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let root = dir.isEmpty
        var u = "https://pan.baidu.com/share/list?web=5&app_id=250528&desc=1&showempty=0&page=1&num=100&order=time&shorturl="
            + enc(surlNo1) + "&root=\(root ? 1 : 0)&view_mode=1&channel=chunlei&web=1&bdstoken=" + BaiduSign.md5Hex(bduss) + "&clienttype=0"
        if !root { u += "&dir=" + enc(dir) }
        var ck = cookie
        if !randsk.isEmpty { ck += "; BDCLND=" + randsk }
        let r = try httpCk("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20, cookieOverride: ck)
        guard let j = jdict(r.body) else { throw IOException("分享列表解析失败") }
        let ec = i(j, "errno", -1)
        if ec != 0 { throw IOException("分享列表失败 (errno \(ec))") }
        var out: [ShareFile] = []
        if let arr = jarr(j["list"]) {
            for it in arr {
                guard let o = jdict(it) else { continue }
                out.append(ShareFile(name: s(o, "server_filename"), size: l(o, "size", 0),
                                     isDir: s(o, "isdir") == "1", fsId: l(o, "fs_id", 0), path: s(o, "path"),
                                     mtime: l(o, "server_mtime", 0)))
            }
        }
        return out
    }

    /// 转存：share/transfer（sekey=randsk URL 解码后传；ondup=newcopy）→ extra.list（每项 to/to_fs_id/from_fs_id）
    static func shareTransfer(_ shareid: String, _ shareUk: String, _ randskDecoded: String, _ fsidListJson: String, _ savePath: String) throws -> [[String: Any]] {
        apiThrottleLight()
        let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
        let u = "https://pan.baidu.com/share/transfer?shareid=\(shareid)&from=\(shareUk)&sekey=" + enc(randskDecoded)
            + "&ondup=newcopy&channel=chunlei&web=1&app_id=250528&bdstoken=" + BaiduSign.md5Hex(bduss) + "&clienttype=0"
        let r = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/",
                         postBody: "fsidlist=" + enc(fsidListJson) + "&path=" + enc(savePath), timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("转存响应异常") }
        let ec = i(j, "errno", -1)
        if ec != 0 {
            let m = s(j, "show_msg")
            throw IOException("转存失败 (errno \(ec)" + (m.isEmpty ? "" : "：\(m)") + ")")
        }
        guard let extra = jdict(j["extra"]), let arr = jarr(extra["list"]) else { return [] }
        return arr.compactMap { jdict($0) }
    }

    /// 分享者信息（pcloud/user/getinfo）→ (uname, avatar_url)
    static func shareUserInfo(_ uk: String) -> (String, String) {
        do {
            apiThrottleLight()
            let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
            let u = "https://pan.baidu.com/pcloud/user/getinfo?query_uk=\(uk)&bdstoken=" + BaiduSign.md5Hex(bduss)
                + "&channel=chunlei&clienttype=0&web=1&app_id=250528"
            let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
            if let j = jdict(r.body), let ui = jdict(j["user_info"]) { return (s(ui, "uname"), s(ui, "avatar_url")) }
        } catch { }
        return ("", "")
    }

    /// 建目录（幂等：已存在等错误忽略）
    static func ensureDir(_ path: String) {
        do {
            apiThrottleLight()
            let bduss = BaiduSign.cookieVal(cookie, "BDUSS")
            let u = "https://pan.baidu.com/api/create?a=commit&bdstoken=" + BaiduSign.md5Hex(bduss)
                + "&channel=chunlei&web=1&app_id=250528&clienttype=0"
            _ = try http("POST", u, ua: UA_WEB, referer: "https://pan.baidu.com/",
                         postBody: "path=" + enc(path) + "&isdir=1&block_list=" + enc("[]"), timeout: 20)
        } catch { }
    }

    /// 网盘配额 → (used, total)
    static func getQuota() throws -> [Int64] {
        apiThrottle()
        let u = "https://pan.baidu.com/api/quota?checkexpire=1&checkfree=1&channel=chunlei&clienttype=0&web=1&app_id=250528"
        let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/disk/main", timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("quota 解析失败") }
        if i(j, "errno", 0) != 0 { throw IOException("quota errno=\(i(j, "errno", -1))") }
        return [l(j, "used", 0), l(j, "total", 0)]
    }

    static func getUsername() -> String {
        do {
            apiThrottle()
            let r = try http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22username%22%5D", ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
            if let j = jdict(r.body), let res = jdict(j["result"]) { return s(res, "username") }
        } catch { }
        return ""
    }

    /// 用户名 + 头像 URL（一次请求：gettemplatevariable fields=[username,photo]）
    static func getUserProfile() -> (name: String, photo: String) {
        do {
            apiThrottle()
            let r = try http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22username%22%2C%22photo%22%5D", ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
            if let j = jdict(r.body), let res = jdict(j["result"]) {
                return (s(res, "username"), s(res, "photo"))
            }
        } catch { }
        return ("", "")
    }

    /// 风控探测（/api/list 探针）→ (状态码, 说明)
    static func checkAccount() -> (String, String) {
        do {
            apiThrottle()
            let u = "https://pan.baidu.com/api/list?dir=%2F&order=time&desc=1&num=1&channel=chunlei&clienttype=0&web=1&app_id=250528"
            let r = try http("GET", u, ua: UA_WEB, referer: "https://pan.baidu.com/", timeout: 20)
            let j = jdict(r.body) ?? [:]
            let errno = i(j, "errno", -1)
            switch errno {
            case 0: return ("ok", "账号正常")
            case -6: return ("invalid", "Cookie 已失效，请重新获取")
            case 31326: return ("limited", "账号被限频（31326），请稍候再试")
            case 31329: return ("banned", "账号命中黑名单（31329）")
            default:
                var m = s(j, "errmsg")
                if m.isEmpty { m = s(j, "show_msg") }
                return ("unknown", "errno=\(errno) \(m)")
            }
        } catch {
            return ("error", "检查失败：\(error.localizedDescription)")
        }
    }

    private static let VIDEO_EXTS: Set<String> = ["mp4", "mkv", "avi", "ts", "mov", "flv", "wmv", "m4v", "rmvb", "mpg", "mpeg", "webm"]

    static func isVideoName(_ name: String) -> Bool {
        guard let i = name.lastIndex(of: ".") else { return false }
        return VIDEO_EXTS.contains(name[name.index(after: i)...].lowercased())
    }

    static func dirOf(_ p: String) -> String {
        guard let i = p.lastIndex(of: "/") else { return "/" }
        if i == p.startIndex { return "/" }
        return String(p[..<i])
    }
}

/// 简易错误类型（对齐 Java 的 IOException 语义）
struct IOException: Error, LocalizedError {
    let message: String
    init(_ m: String) { self.message = m }
    var errorDescription: String? { message }
}
