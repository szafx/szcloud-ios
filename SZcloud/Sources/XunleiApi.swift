import Foundation
import CryptoKit

/// 迅雷云盘文件条目（对应安卓 XunleiApi.XlFile）
struct XlFile: Identifiable, Hashable {
    var id: String = ""
    var name: String = ""
    var isDir: Bool = false
    var size: Int64 = 0
    var mtime: String = ""      // "2026-07-12" 前缀
    var mtimeSec: Int64 = 0
}

/// 迅雷云盘 API（安卓 XunleiApi.java 1:1 移植，2026-12-22 spike）
/// 与百度完全独立的一套登录态：
///   SMS 登录：/xluser.core.login/v3/sendsms → /v3/smslogin → shield/captcha/init → /v1/auth/signin/token
///   续期：POST /v1/auth/token (refresh_token)
///   云盘：GET /drive/v1/files 列表 / GET /drive/v1/files/{id}?usage=PLAY 取直链
/// 每个 drive 请求前先 shield/captcha/init（action = METHOD:/drive/v1/...）拿 X-Captcha-Token；
/// error_code=9 → captcha 过期，重 init 后重试；4122/4121/10/16 → token 过期 → refresh。
enum XunleiApi {

    static let CLIENT_ID = "Xp6vsxz_7IYVw2BB"
    static let CLIENT_SECRET = "Xp6vsy4tN9toTVdMSpomVdXpRmES"
    static let CLIENT_VERSION = "8.31.0.9726"
    static let PKG = "com.xunlei.downloadprovider"
    static let APPID = "40"
    static let APPKEY = "34a062aaa22f906fca4fefe9fb3a3021"
    static let SALTS = [
        "9uJNVj/wLmdwKrJaVj/omlQ", "Oz64Lp0GigmChHMf/6TNfxx7O9PyopcczMsnf",
        "Eb+L7Ce+Ej48u", "jKY0",
        "ASr0zCl6v8W4aidjPK5KHd1Lq3t+vBFf41dqv5+fnOd", "wQlozdg6r1qxh0eRmt3QgNXOvSZO6q/GXK",
        "gmirk+ciAvIgA/cxUUCema47jr/YToixTT+Q6O", "5IiCoM9B1/788ntB",
        "P07JH0h6qoM6TSUAK2aL9T5s2QBVeY9JWvalf", "+oK0AN",
    ]
    static let UA = "ANDROID-com.xunlei.downloadprovider/8.31.0.9726 netWorkType/5G appid/40 "
        + "deviceName/Xiaomi_M2004j7ac deviceModel/M2004J7AC OSVersion/12 protocolVersion/301 "
        + "platformVersion/10 sdkVersion/512000 Oauth2Client/0.9 (Linux 4_14_186-perf-gddfs8vbb238b) (JAVA 0)"
    static let SMS_UA = "android-ok-http-client/xl-acc-sdk/version-5.0.12.512000"
    static let XLUSER = "https://xluser-ssl.xunlei.com"
    static let DRIVE = "https://api-pan.xunlei.com/drive/v1"
    static let GATEWAY = "https://api-gateway-pan.xunlei.com"
    static let DLJ_BASE = "https://dlj.8uri.cn"
    static let JUMP_API = "https://api-shoulei-ssl.xunlei.com/xlppc.searcher.api/jump"
    static let KOU_UA = "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) "
        + "Chrome/108.0.5359.215 Safari/537.36 TBC/1.3.3.999 Thunder/12.4.4.3740"

    // ---------- 登录态（内存 + Prefs["xl_token"]） ----------

    static var accessToken = ""
    static var refreshToken = ""
    static var userId = ""
    static var deviceId = ""
    static var expiresAt: Int64 = 0
    static var captchaToken = ""

    static var smsCreditkey = ""
    static var smsToken = ""
    static var smsPhone = ""

    static func loadToken() {
        let s = Prefs.pString("xl_token", "")
        guard !s.isEmpty, let d = s.data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        accessToken = (j["access_token"] as? String) ?? ""
        refreshToken = (j["refresh_token"] as? String) ?? ""
        userId = (j["user_id"] as? String) ?? ""
        deviceId = (j["device_id"] as? String) ?? ""
        expiresAt = (j["expires_at"] as? NSNumber)?.int64Value ?? 0
    }

    static func saveToken() {
        let j: [String: Any] = ["access_token": accessToken, "refresh_token": refreshToken,
                                "user_id": userId, "device_id": deviceId, "expires_at": expiresAt]
        if let d = try? JSONSerialization.data(withJSONObject: j), let s = String(data: d, encoding: .utf8) {
            Prefs.pSetString("xl_token", s)
        }
    }

    static var isLoggedIn: Bool { !accessToken.isEmpty }

    static func logout() {
        accessToken = ""; refreshToken = ""; userId = ""; expiresAt = 0; captchaToken = ""
        Prefs.pSetString("xl_token", "")
    }

    static func importToken(access: String, refresh: String, uid: String, dev: String, expSec: Int64) {
        accessToken = access; refreshToken = refresh; userId = uid; deviceId = dev; expiresAt = expSec
        saveToken()
    }

    // ---------- 小工具 ----------

    static func md5hex(_ s: String) -> String { BaiduApi.md5Hex(s) }

    static func sha1hex(_ s: String) -> String {
        let d = Insecure.SHA1.hash(data: Data(s.utf8))
        return d.map { String(format: "%02x", $0) }.joined()
    }

    static func devicesign() -> String {
        return "div101." + deviceId + md5hex(sha1hex(deviceId + PKG + APPID + APPKEY))
    }

    static func captchaSign(_ tsMs: Int64) -> String {
        var s = CLIENT_ID + CLIENT_VERSION + PKG + deviceId + String(tsMs)
        for salt in SALTS { s = md5hex(s + salt) }
        return "1." + s
    }

    // ---------- HTTP（同步） ----------

    static func http(_ method: String, _ urlStr: String, headers: [String: String]?,
                     body: String?, timeout: TimeInterval = 30) throws -> (code: Int, body: String) {
        guard let url = URL(string: urlStr) else { throw IOException("迅雷 URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if let hs = headers { for (k, v) in hs { req.setValue(v, forHTTPHeaderField: k) } }
        if let body = body {
            req.httpBody = body.data(using: .utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        let sem = DispatchSemaphore(value: 0)
        var out = (code: -1, body: "")
        var err: Error?
        let task = URLSession.shared.dataTask(with: req) { data, resp, e in
            defer { sem.signal() }
            if let e = e { err = e; return }
            out.code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            out.body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        task.resume()
        sem.wait()
        if let e = err { throw IOException("迅雷网络错误：\(e.localizedDescription)") }
        return out
    }

    static func jdict(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func jstr(_ j: [String: Any], _ k: String) -> String {
        if let s = j[k] as? String { return s }
        if let n = j[k] as? NSNumber { return n.stringValue }
        return ""
    }

    static func jint(_ j: [String: Any], _ k: String) -> Int {
        if let n = j[k] as? NSNumber { return n.intValue }
        if let s = j[k] as? String { return Int(s) ?? 0 }
        return 0
    }

    static func toJSON(_ obj: Any) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
           let s = String(data: d, encoding: .utf8) { return s }
        return "{}"
    }

    static func baseH() -> [String: String] {
        return ["user-agent": UA, "accept": "application/json;charset=UTF-8",
                "x-device-id": deviceId, "x-client-id": CLIENT_ID,
                "x-client-version": CLIENT_VERSION, "content-type": "application/json"]
    }

    static func smsH() -> [String: String] {
        return ["user-agent": SMS_UA, "content-type": "application/json"]
    }

    // ---------- SMS 登录 ----------

    static func baseLoginBody(_ creditKey: String) -> [String: Any] {
        var b: [String: Any] = [
            "protocolVersion": "301",
            "sequenceNo": String(10000000 + Int.random(in: 0..<90000000)),
            "platformVersion": "10",
            "isCompressed": "0",
            "appid": APPID,
            "clientVersion": CLIENT_VERSION,
            "peerID": "00000000000000000000000000000000",
            "appName": "ANDROID-" + PKG,
            "sdkVersion": "231500",
            "devicesign": devicesign(),
            "netWorkType": "WIFI",
            "providerName": "NONE",
            "deviceModel": "M2004J7AC",
            "deviceName": "Xiaomi_M2004j7ac",
            "OSVersion": "12",
            "creditkey": creditKey,
            "hl": "zh-CN",
        ]
        return b
    }

    /// 发验证码。失败抛异常（message 可直接展示）。
    static func sendSms(_ phone: String) throws {
        if deviceId.isEmpty { deviceId = md5hex(phone + "szcloud") }
        var body = baseLoginBody("")
        body["mobile"] = phone
        body["register"] = "0"
        let r = try http("POST", XLUSER + "/xluser.core.login/v3/sendsms", headers: smsH(),
                         body: toJSON(body), timeout: 30)
        guard let j = jdict(r.body) else { throw IOException("sendsms 响应异常 (HTTP \(r.code))") }
        if j["creditkey"] != nil || j["token"] != nil {
            smsCreditkey = jstr(j, "creditkey")
            smsToken = jstr(j, "token")
            smsPhone = phone
            return
        }
        var msg = jstr(j, "error_desc")
        if msg.isEmpty { msg = jstr(j, "error") }
        if msg.isEmpty { msg = "sendsms 失败 HTTP \(r.code)" }
        throw IOException(msg)
    }

    /// 验证码登录。成功返回 true（token 已存）。
    static func login(_ code: String) throws {
        var body = baseLoginBody(smsCreditkey)
        body["mobile"] = smsPhone
        body["smsCode"] = code
        body["token"] = smsToken
        body["register"] = "0"
        let r = try http("POST", XLUSER + "/xluser.core.login/v3/smslogin", headers: smsH(),
                         body: toJSON(body), timeout: 30)
        guard let j = jdict(r.body) else { throw IOException("smslogin 响应异常 (HTTP \(r.code))") }
        let sid = jstr(j, "sessionID")
        if sid.isEmpty {
            var msg = jstr(j, "error_desc")
            if msg.isEmpty { msg = jstr(j, "error") }
            if msg.isEmpty { msg = "smslogin 失败 HTTP \(r.code)" }
            throw IOException(msg)
        }
        let uid = jstr(j, "userID")
        // captcha（action=POST:/v1/auth/signin/token，meta 带 phone_number）
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let meta: [String: Any] = [
            "client_version": CLIENT_VERSION, "package_name": PKG,
            "timestamp": String(ts), "captcha_sign": captchaSign(ts), "phone_number": smsPhone,
        ]
        captchaToken = ""
        let cap = try shieldInit("POST:/v1/auth/signin/token", meta: meta)
        let b3: [String: Any] = [
            "client_id": CLIENT_ID, "client_secret": CLIENT_SECRET,
            "provider": "access_end_point_token", "signin_token": sid,
        ]
        var h3 = baseH()
        h3["X-Captcha-Token"] = cap
        let r3 = try http("POST", XLUSER + "/v1/auth/signin/token", headers: h3, body: toJSON(b3), timeout: 30)
        guard let j3 = jdict(r3.body) else { throw IOException("signin/token 响应异常") }
        let at = jstr(j3, "access_token")
        if at.isEmpty { throw IOException("signin/token 失败: \(r3.body.prefix(120))") }
        accessToken = at
        refreshToken = jstr(j3, "refresh_token")
        let exp = (j3["expires_in"] as? NSNumber)?.int64Value ?? 7200
        expiresAt = Int64(Date().timeIntervalSince1970) + exp
        let uid2 = jstr(j3, "user_id")
        userId = uid2.isEmpty ? uid : uid2
        saveToken()
    }

    /// shield/captcha/init。返回 captcha_token（并缓存）。
    @discardableResult
    static func shieldInit(_ action: String, meta: [String: Any]) throws -> String {
        var m = meta
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        m["client_version"] = CLIENT_VERSION
        m["package_name"] = PKG
        m["timestamp"] = String(ts)
        m["captcha_sign"] = captchaSign(ts)
        let body: [String: Any] = [
            "action": action, "captcha_token": captchaToken, "client_id": CLIENT_ID,
            "device_id": deviceId, "meta": m,
            "redirect_uri": "xlaccsdk01://xunlei.com/callback?state=harbor",
        ]
        let r = try http("POST", XLUSER + "/v1/shield/captcha/init", headers: baseH(), body: toJSON(body), timeout: 30)
        guard let j = jdict(r.body) else { throw IOException("captcha/init 响应异常 (HTTP \(r.code))") }
        let cap = jstr(j, "captcha_token")
        if !cap.isEmpty { captchaToken = cap }
        return captchaToken
    }

    // ---------- token 续期 ----------

    @discardableResult
    static func doRefresh() -> Bool {
        do {
            let enc = qenc(refreshToken)
            let form = "grant_type=refresh_token&client_id=\(CLIENT_ID)&client_secret=\(CLIENT_SECRET)&refresh_token=\(enc)"
            let h: [String: String] = ["X-Device-Id": deviceId, "Content-Type": "application/x-www-form-urlencoded"]
            let r = try http("POST", XLUSER + "/v1/auth/token", headers: h, body: form, timeout: 30)
            guard let j = jdict(r.body) else { return false }
            let at = jstr(j, "access_token")
            if at.isEmpty { return false }
            accessToken = at
            if j["refresh_token"] != nil { refreshToken = jstr(j, "refresh_token") }
            let exp = (j["expires_in"] as? NSNumber)?.int64Value ?? 7200
            expiresAt = Int64(Date().timeIntervalSince1970) + exp
            saveToken()
            return true
        } catch { return false }
    }

    static func ensureFresh() {
        if !accessToken.isEmpty, Int64(Date().timeIntervalSince1970) > expiresAt - 300 {
            doRefresh()
        }
    }

    // ---------- drive API ----------

    static func stripQuery(_ pq: String) -> String {
        if let i = pq.firstIndex(of: "?") { return String(pq[..<i]) }
        return pq
    }

    /// auth=false → 游客请求（不带 Authorization，仍需 X-Captcha-Token）——读别人的分享用
    static func api(_ method: String, _ pathQuery: String, body: [String: Any]? = nil, auth: Bool = true) throws -> [String: Any] {
        if auth { ensureFresh() }
        let action = method + ":/drive/v1" + stripQuery(pathQuery)
        var meta: [String: Any] = ["user_id": userId]
        try shieldInit(action, meta: meta)
        for attempt in 0..<3 {
            var h = baseH()
            if auth { h["Authorization"] = "Bearer " + accessToken }
            h["X-Captcha-Token"] = captchaToken
            let r = try http(method, DRIVE + pathQuery, headers: h, body: body.map { toJSON($0) }, timeout: 30)
            guard let j = jdict(r.body) else {
                throw IOException("迅雷非 JSON 响应 HTTP \(r.code): \(r.body.prefix(100))")
            }
            let ec = jint(j, "error_code")
            if ec == 9 && attempt < 2 {                     // captcha 过期 → 重新 init
                try shieldInit(action, meta: meta)
                continue
            }
            if auth && (ec == 4122 || ec == 4121 || ec == 10 || ec == 16) && attempt < 2 {
                if doRefresh() { continue }
            }
            return j
        }
        throw IOException("迅雷 api 失败")
    }

    /// api-gateway 网关 GET（search 等）：action = "GET:<path去掉query>"
    static func gwGet(_ pathQuery: String) throws -> [String: Any] {
        ensureFresh()
        let action = "GET:" + stripQuery(pathQuery)
        let meta: [String: Any] = ["user_id": userId]
        try shieldInit(action, meta: meta)
        for attempt in 0..<3 {
            var h = baseH()
            h["Authorization"] = "Bearer " + accessToken
            h["X-Captcha-Token"] = captchaToken
            let r = try http("GET", GATEWAY + pathQuery, headers: h, body: nil, timeout: 30)
            guard let j = jdict(r.body) else {
                throw IOException("迅雷网关非 JSON HTTP \(r.code): \(r.body.prefix(100))")
            }
            var ec = jint(j, "error_code")
            if ec == 0 { ec = jint(j, "code") }
            if ec == 9 && attempt < 2 {
                try shieldInit(action, meta: meta)
                continue
            }
            return j
        }
        throw IOException("迅雷网关失败")
    }

    /// 业务失败就抛：error_code 非 0 → 抛中文可读消息
    static func ok(_ j: [String: Any], _ what: String) throws -> [String: Any] {
        let ec = jint(j, "error_code")
        if ec != 0 {
            var msg = jstr(j, "error_description")
            if msg.isEmpty { msg = jstr(j, "error") }
            if msg.isEmpty { msg = "error_code \(ec)" }
            throw IOException("\(what)失败: \(msg)")
        }
        return j
    }

    // ---------- 云盘文件 ----------

    static func parseFile(_ o: [String: Any]) -> XlFile {
        var f = XlFile()
        f.id = jstr(o, "id")
        f.name = jstr(o, "name")
        f.isDir = jstr(o, "kind") == "drive#folder"
        f.size = (o["size"] as? NSNumber)?.int64Value ?? Int64(jstr(o, "size")) ?? 0
        let mt = jstr(o, "modified_time")
        f.mtime = mt.count >= 10 ? String(mt.prefix(10)) : mt
        f.mtimeSec = parseIsoSec(mt)
        return f
    }

    static func parseIsoSec(_ s: String) -> Int64 {
        guard s.count >= 19 else { return 0 }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        let d = f.date(from: String(s.prefix(19)))
        return d.map { Int64($0.timeIntervalSince1970) } ?? 0
    }

    static func qenc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters:
            CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? s
    }

    /// 列目录。parentId 为空 = 根。
    static func listFiles(_ parentId: String) throws -> [XlFile] {
        let q = "?space=&parent_id=" + qenc(parentId)
            + "&limit=100&with_audit=true&refresh=true&__sync=true&__type=drive"
            + "&filters=" + qenc("{\"phase\":{\"eq\":\"PHASE_TYPE_COMPLETE\"},\"trashed\":{\"eq\":false}}")
        let j = try api("GET", "/files" + q)
        var out: [XlFile] = []
        for o in (j["files"] as? [[String: Any]]) ?? [] { out.append(parseFile(o)) }
        return out
    }

    /// 取云盘文件直链（usage=PLAY → pt=0 的快速链）。
    /// 1.2.46: 试用窗口内（XunleiTrialModel.windowActive）改用 usage=FETCH 拿 trial=2 链（hspu=1, ms=2MB）——
    /// 窗口内 PLAY 会返回空 web_content_link（12-25 实测）；trial 链要 Chrome-34 UA（下载端已切）。
    static func getFileLink(_ fileId: String) throws -> String {
        if XunleiTrialModel.shared.windowActive {
            if let link = try? fetchFileLink(fileId) { return link }
        }
        let j = try api("GET", "/files/" + qenc(fileId) + "?space=&usage=PLAY")
        let link = jstr(j, "web_content_link")
        if link.isEmpty {
            var e = jstr(j, "error")
            if e.isEmpty { e = jstr(j, "error_code") }
            throw IOException("迅雷无直链 \(e)")
        }
        return link
    }

    /// usage=FETCH：平时同 PLAY；试用窗口内返回 trial=2 链
    static func fetchFileLink(_ fileId: String) throws -> String {
        let j = try api("GET", "/files/" + qenc(fileId) + "?space=&usage=FETCH")
        let link = jstr(j, "web_content_link")
        if link.isEmpty { throw IOException("迅雷无直链(fetch)") }
        return link
    }

    // ---------- 文件管理（mkdir / PATCH rename / batchMove / batchCopy / batchTrash / about） ----------

    static func mkdir(parentId: String, name: String) throws -> String {
        let j = try ok(api("POST", "/files", body: ["kind": "drive#folder", "name": name, "parent_id": parentId]), "新建文件夹")
        guard let f = j["file"] as? [String: Any] else { throw IOException("新建文件夹失败: 无 file 字段") }
        return jstr(f, "id")
    }

    static func renameFile(_ id: String, newName: String) throws {
        _ = try ok(api("PATCH", "/files/" + qenc(id), body: ["name": newName]), "重命名")
    }

    static func batchMove(_ ids: [String], toParentId: String) throws {
        _ = try ok(api("POST", "/files:batchMove?_from=", body: ["to": ["parent_id": toParentId], "ids": ids]), "移动")
    }

    static func batchCopy(_ ids: [String], toParentId: String) throws {
        _ = try ok(api("POST", "/files:batchCopy?_from=", body: ["to": ["parent_id": toParentId], "ids": ids]), "复制")
    }

    static func batchTrash(_ ids: [String]) throws {
        _ = try ok(api("POST", "/files:batchTrash", body: ["space": "", "ids": ids]), "删除")
    }

    /// 云盘空间：/about → (used, total)
    static func aboutQuota() throws -> (used: Int64, total: Int64) {
        let j = try api("GET", "/about")
        guard let q = j["quota"] as? [String: Any] else { return (0, 0) }
        return (Int64(jstr(q, "usage")) ?? 0, Int64(jstr(q, "limit")) ?? 0)
    }

    /// 1.2.47: 迅雷账号昵称+头像（12-25 抓包：dy1-vip-ssl /logininfo/compose，Bearer + x-captcha-token + UA okhttp/5.3.0）
    /// 响应 data.common.nickname / avatar（无自定义头像时 avatar = .../avatar/default → 当空处理，用占位图标）
    static func userProfile() throws -> (nickname: String, avatar: String) {
        ensureFresh()
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let path = "/logininfo/compose?t=\(ts)&info=download-browser-shiting"
        try shieldInit("GET:/logininfo/compose", meta: ["user_id": userId])
        let h: [String: String] = [
            "accept": "application/json, text/plain, */*",
            "vip_brand_icon_version": "1",
            "authorization": "Bearer " + accessToken,
            "x-captcha-token": captchaToken,
            "user-agent": "okhttp/5.3.0",
        ]
        let r = try http("GET", "https://dy1-vip-ssl.xunlei.com" + path, headers: h, body: nil, timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("迅雷资料响应异常 (HTTP \(r.code))") }
        let data = (j["data"] as? [String: Any]) ?? [:]
        let common = (data["common"] as? [String: Any]) ?? [:]
        var avatar = jstr(common, "avatar")
        if avatar.contains("%s") || avatar.hasSuffix("/avatar/default") { avatar = "" }
        return (jstr(common, "nickname"), avatar)
    }

    // ---------- 分享（游客读 / 转存） ----------

    struct XlShareInfo {
        var shareId = ""
        var status = ""
        var statusText = ""
        var passCodeToken = ""
        var nextPageToken = ""
        var ownerName = ""
        var ownerId = ""
        var fileNum = 0
        var files: [XlFile] = []
    }

    static func shareInfo(_ shareId: String, passCode: String) throws -> XlShareInfo {
        let q = "/share?share_id=" + qenc(shareId) + "&pass_code=" + qenc(passCode) + "&thumbnail_size=SIZE_SMALL"
        let j = try api("GET", q, auth: false)
        var s = XlShareInfo()
        s.shareId = shareId
        s.status = jstr(j, "share_status")
        s.statusText = jstr(j, "share_status_text")
        s.passCodeToken = jstr(j, "pass_code_token")
        s.nextPageToken = jstr(j, "next_page_token")
        s.fileNum = Int(jstr(j, "file_num")) ?? 0
        if let ui = j["user_info"] as? [String: Any] {
            s.ownerName = jstr(ui, "nickname")
            s.ownerId = jstr(ui, "user_id")
        }
        for o in (j["files"] as? [[String: Any]]) ?? [] { s.files.append(parseFile(o)) }
        return s
    }

    static func shareDetail(shareId: String, parentId: String, passCodeToken: String, pageToken: String) throws -> [XlFile] {
        let q = "/share/detail?share_id=" + qenc(shareId)
            + "&parent_id=" + qenc(parentId)
            + "&pass_code_token=" + qenc(passCodeToken)
            + "&thumbnail_size=SIZE_SMALL&page_token=" + qenc(pageToken)
        let j = try api("GET", q, auth: false)
        var out: [XlFile] = []
        for o in (j["files"] as? [[String: Any]]) ?? [] { out.append(parseFile(o)) }
        return out
    }

    static func shareRestore(shareId: String, passCodeToken: String, fileIds: [String], parentId: String = "") throws -> [String: Any] {
        var b: [String: Any] = [
            "share_id": shareId, "pass_code_token": passCodeToken,
            "file_ids": fileIds, "ancestor_ids": [String](),
            "preset_rebuild": true, "params": [String: Any](),
        ]
        if !parentId.isEmpty {
            b["parent_id"] = parentId
            b["specify_parent_id"] = true
        } else {
            b["specify_parent_id"] = false
        }
        return try ok(api("POST", "/share/restore", body: b), "转存")
    }

    // ---------- 全盘搜索 ----------

    static func searchDrive(_ keyword: String, limit: Int = 100) throws -> [XlFile] {
        let q = "/xlppc.searcher.api/drive_file_search?user_id=" + qenc(userId)
            + "&keyword=" + qenc(keyword) + "&limit=\(limit)&space=*"
        let j = try gwGet(q)
        var out: [XlFile] = []
        if let data = j["data"] as? [String: Any], let arr = data["files"] as? [[String: Any]] {
            for o in arr { out.append(parseFile(o)) }
        }
        return out
    }

    // ---------- 口令解析 ----------

    /// 迅雷口令（#x<code>#）：GET dlj.8uri.cn/dlj/<code>/url → 目标链接
    static func resolveDlj(_ code: String) throws -> String {
        let r = try http("GET", DLJ_BASE + "/dlj/" + qenc(code) + "/url", headers: baseH(), body: nil, timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("口令解析响应异常 (HTTP \(r.code))") }
        if jstr(j, "result").lowercased() != "ok" { throw IOException("口令无效或已过期") }
        var u = jstr(j, "url")
        if u.isEmpty { u = findUrlInJson(j) ?? "" }
        if u.isEmpty { throw IOException("口令解析无链接") }
        return u
    }

    /// 迅雷中文云盘口令（如「阿闯笔记」）→ 分享页 location（含 pan.xunlei.com/s/<id>?pwd=）
    static func resolveKouling(_ keyword: String) throws -> String {
        let wd = qenc(keyword.trimmingCharacters(in: .whitespaces))
        let url = JUMP_API + "?noredirect=1&t=20&wd=" + wd + "&tn=15007414_5_dg&src=lm&ls=sm3016480&lm_extend=ctype:31"
        let h = ["User-Agent": KOU_UA, "Accept": "*/*", "Origin": "https://sl-m-ssl.xunlei.com",
                 "Referer": "https://sl-m-ssl.xunlei.com/", "Accept-Language": "zh-CN"]
        let r = try http("GET", url, headers: h, body: nil, timeout: 20)
        guard let j = jdict(r.body) else { throw IOException("口令解析响应异常 (HTTP \(r.code))") }
        let ext = j["ext"] as? [String: Any]
        let kt = ext.flatMap { jstr($0, "kouling_type") } ?? ""
        let loc = jstr(j, "location")
        if kt != "share_page" || !loc.contains("pan.xunlei.com/s/") {
            throw IOException("口令「\(keyword)」没有对应的网盘分享")
        }
        return loc
    }

    static func findUrlInJson(_ node: Any) -> String? {
        if let o = node as? [String: Any] {
            for k in ["url", "long_url", "target_url", "link"] {
                if let v = o[k] as? String, v.hasPrefix("http") { return v }
            }
            for (_, v) in o { if let u = findUrlInJson(v) { return u } }
        } else if let a = node as? [Any] {
            for v in a { if let u = findUrlInJson(v) { return u } }
        } else if let s = node as? String, s.hasPrefix("http") {
            return s
        }
        return nil
    }
}
