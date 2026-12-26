import Foundation
import CommonCrypto
import Security
import UIKit

/// SAPI native 登录（百度网盘 iOS 13.40.0 `/wp/api/login` 复刻）—— 2026-12-26 逆向。
///
/// 全流程纯 HTTP（不走 WebView）：
///   1. GET  wappass `/wp/api/security/antireplaytoken` → `time`（10 位 hex 字符串，不是十进制）
///   2. POST passport `/cap/init`（scene=login&ver=2&_=<ms>&type=&ak=…）→ tk→k、ds→s
///   3. POST wappass `/wp/api/login`（27 参数 + s/k + sig；Cookie: cuid=<SAPICUID>）
///      · username = RSA_le(base64(全名账号))      ← 必须全名（打码名 "py***78" 会被拒 400010）
///      · password = RSA_le(密码 + serverTime)
///      · sig = md5(排序 "k=v&" 串 + "sign_key=" + appkey)
///      · di = AES128-CBC(39 字段 \x01 串, 空格 pad) 的 "<iv>_<b64密文>_<md5尾6>"
///   4. errInfo.no == "0" → data.bduss / data.ptoken
///
/// 必要条件（消融实验结论）：cookie cuid = 该设备 SAPICUID("d2cc…")、全名账号、新鲜 cap/init 的 s/k。
/// 之后会话是「app 会话」：BaiduApi 的 UA 必须是 iPhone UA
/// （Chrome UA 会导致 gettemplatevariable/quota errno -6）→ 见 Prefs.nativeLogin + BaiduApi.UA_WEB。
enum NativeLogin {

    // MARK: - 常量（官方 App 13.40.0 逆向）

    private static let APPKEY = "0c2d71b9d3aee3947c59a7480df05e85"
    static let SAPICUID = "d2cc703ed0331dba42e260bf31e28ba4"
    private static let ZID = "dxDYsH_rwcF9bhCQ5Dn16R5Bt4tgSCYb12W6s09bBQvnmBZtjAniUpM1-1yMknxmmqkxVQRXc3l2bFii89hZkvQ"
    static let TCUID = "F6006EDFEC05ACCA3D8498E6041FE10EC2671E561FLLSBKJTSN"
    private static let SAPI_UID = "136597924"
    private static let DI_KEY = Array("OaLhzOKTTQGLw8hP".utf8)
    private static let UA_SAPI = "netdisk_iPhone/13.40.0 (iPhone; iOS 16.2) sapi_ios/9.9.13"
    private static let UA_CAP = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148;netdisk;13.40.0;iPhone14ProMax;ios-iphone;16.2;zh_CN;JSbridge4.4.2;jointBridge;1.1.0; Sapi_1.0.7_iOS_%E7%99%BE%E5%BA%A6%E7%BD%91%E7%9B%98_13.40.0_iPhone15,3_16.2_Sapi"
    private static let CAP_AK = "1e3f2dd1c81f2075171a547893391274"
    private static let RSA_N_HEX = "b3c61ebba4659c4ce3639287ee871f1f48f7930ea977991c7afe3cc442fea49643212e7d570c853f368065cc57a2014666da8ae7d493fd47d171c0d894eee3ed7f99f6798b7ffd7b5873227038ad23e3197631a8cb642213b9f27d4901ab0d92bfa27542ae890855396ed92775255c977f5c302f1e7ed4b1e369c12cb6b1822f"
    private static let LOGIN_INTERFACE = "https://wappass.baidu.com/wp/api/login"

    struct LoginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ m: String) { message = m }
    }

    /// 1.2.33: 400023（换设备/换账号 → 强制安全验证）→ 带 gotoUrl + 登录会话 cookie 给 UI 弹 WKWebView。
    /// authwidget 页面必须带「同一登录会话的 cookie」打开（cuid/BAIDUID/logTraceID…），
    /// 不带 → /v3/api/auth/widget 回 110001 参数错误（页面显示「系统繁忙」）。
    struct VerifyRequest: Error, Identifiable {
        let id = UUID()
        let gotoUrl: String
        let cookies: [String: String]
    }

    /// 1.2.33 测试钩子：Prefs "loginCuidTest" 非空 → 登录 cookie 的 cuid 用它（触发 400023 验证流程真机自测）。
    static func loginCuid() -> String {
        let t = Prefs.pString("loginCuidTest", "")
        return t.isEmpty ? SAPICUID : t
    }

    // MARK: - 对外入口

    /// 账号密码 native 登录。成功返回可直接用于 BaiduApi.cookie 的 cookie 串。
    static func login(account: String, password: String) throws -> String {
        let sess = makeSession()
        let now = Date().timeIntervalSince1970
        let serverTime = try fetchServerTime(sess, now: now)
        let cap = try capInit(sess)
        let resp = try postLogin(sess, account: account, password: password, serverTime: serverTime, s: cap.ds, k: cap.tk)
        let errInfo = (resp["errInfo"] as? [String: Any]) ?? [:]
        let no = "\(errInfo["no"] ?? "")"
        let data = (resp["data"] as? [String: Any]) ?? [:]
        let bduss = (data["bduss"] as? String) ?? ""

        // 1.2.33: 400023 → 抛 VerifyRequest（gotoUrl + 本次登录会话的 cookie）→ UI 弹 WebView 走短信验证
        if no == "400023" {
            let gu = (data["gotoUrl"] as? String) ?? (data["verifyUrl"] as? String) ?? ""
            if !gu.isEmpty {
                var ck: [String: String] = [:]
                if let store = sess.configuration.httpCookieStorage {
                    for c in (store.cookies ?? []) where c.domain.contains("baidu.com") {
                        ck[c.name] = c.value
                    }
                }
                ck["cuid"] = loginCuid()   // 必需：登录会话的 cuid（cookie 里必须一致）
                throw VerifyRequest(gotoUrl: gu, cookies: ck)
            }
        }

        guard no == "0", !bduss.isEmpty else {
            throw LoginError(friendlyError(no: no, msg: (errInfo["msg"] as? String) ?? ""))
        }
        let ptoken = (data["ptoken"] as? String) ?? ""
        Prefs.nativeLogin = true
        var parts = ["BDUSS=\(bduss)"]
        if !ptoken.isEmpty { parts.append("PTOKEN=\(ptoken)") }
        parts.append("BAIDU_TPL=netdisk")
        parts.append("cuid=\(loginCuid())")
        parts.append("tcuid=\(TCUID)")
        return parts.joined(separator: "; ")
    }

    private static func friendlyError(no: String, msg: String) -> String {
        switch no {
        case "400010": return "账号或密码错误（400010）"
        case "400023": return "该设备需要安全验证（400023）：先用网页登录/官方App 登录一次再试"
        case "50052": return "登录被拒（50052）"
        case "400011": return "账号格式错误（400011）"
        default:
            if !msg.isEmpty { return "登录失败（\(no)）：\(msg)" }
            return "登录失败（\(no.isEmpty ? "?" : no)）"
        }
    }

    // MARK: - HTTP 基础

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 40
        return URLSession(configuration: cfg)
    }

    private static func send(_ sess: URLSession, _ req: URLRequest) throws -> (Int, String) {
        let sem = DispatchSemaphore(value: 0)
        var code = -1
        var body = ""
        var err: Error?
        sess.dataTask(with: req) { data, resp, e in
            defer { sem.signal() }
            if let e = e { err = e; return }
            code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }.resume()
        sem.wait()
        if let err = err { throw err }
        return (code, body)
    }

    private static func jdict(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }

    // MARK: - 流程各步

    /// 1) antireplaytoken → serverTime（响应 time 字段，10 位 hex 字符串）
    private static func fetchServerTime(_ sess: URLSession, now: TimeInterval) throws -> String {
        let ms = Int64(now * 1000)
        let urlStr = "https://wappass.baidu.com/wp/api/security/antireplaytoken?tt=\(ms)&appid=1&tpl=netdisk&clientfrom=native&time=\(Int64(now))"
        guard let url = URL(string: urlStr) else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        let (_, body) = try send(sess, req)
        guard let j = jdict(body), let t = j["time"] as? String, !t.isEmpty else {
            throw LoginError("antireplaytoken 响应异常")
        }
        return t
    }

    /// 2) cap/init → (tk, ds)；tk = 登录的 k，ds = 登录的 s
    private static func capInit(_ sess: URLSession) throws -> (tk: String, ds: String) {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        let refer = "https://wappass.baidu.com/static/activity/pass-machine.html?clientfrom=native&client=ios&ak=\(CAP_AK)&type=&scene=login&timestamp=\(ms)"
        guard let url = URL(string: "https://passport.baidu.com/cap/init") else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_CAP, forHTTPHeaderField: "User-Agent")
        req.setValue(refer, forHTTPHeaderField: "Referer")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "scene=login&ver=2&_=\(ms)&type=&ak=\(CAP_AK)".data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body), let d = j["data"] as? [String: Any],
              let tk = d["tk"] as? String, let ds = d["ds"] as? String, !tk.isEmpty, !ds.isEmpty else {
            throw LoginError("cap/init 响应异常")
        }
        return (tk, ds)
    }

    /// 3) /wp/api/login（27 参数 + s/k + sig，Cookie: cuid）
    private static func postLogin(_ sess: URLSession, account: String, password: String,
                                  serverTime: String, s: String, k: String) throws -> [String: Any] {
        let now = Date().timeIntervalSince1970
        let tms = String(Int64(now * 1000))
        let sessionId = BaiduApi.md5Hex(UUID().uuidString + tms)
        var p: [String: String] = [
            "sdk_version": "9.9.13",
            "loginmerge": "1",
            "appid": "1",
            "lang": "zh-cn",
            "clientfrom": "native",
            "time": String(Int64(now)),
            "session_id": sessionId,
            "username": encryptString(account, isBase64: true),
            "clientid": SAPICUID,
            "client": "ios",
            "alg": "v3",
            "supphttps": "1",
            "isphone": "0",
            "t": tms,
            "isEncrypted": "1",
            "nalogin": "1",
            "di": diEncrypt(LOGIN_INTERFACE),
            "enableExternalWeb": "0",
            "adapter": "3",
            "sdkversion": "9.9.13",
            "cv": "170601",
            "tpl": "netdisk",
            "supFaceLogin": "1",
            "scanface": "1",
            "password": encryptString(password + serverTime, isBase64: false),
            "logLoginType": "sdk_login",
            "liveAbility": "1",
            "s": s,
            "k": k,
        ]
        p["sig"] = genSig(p)

        guard let url = URL(string: LOGIN_INTERFACE) else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("cuid=\(loginCuid())", forHTTPHeaderField: "Cookie")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.httpBody = formBody(p).data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body) else { throw LoginError("登录响应异常") }
        return j
    }

    // MARK: - 编码 / 签名

    private static func urlEnc(_ s: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func formBody(_ p: [String: String]) -> String {
        p.keys.sorted().map { "\(urlEnc($0))=\(urlEnc(p[$0] ?? ""))" }.joined(separator: "&")
    }

    private static func genSig(_ p: [String: String]) -> String {
        let s = p.keys.sorted().map { "\($0)=\(p[$0] ?? "")&" }.joined()
        return BaiduApi.md5Hex(s + "sign_key=" + APPKEY)
    }

    // MARK: - RSA（textbook 1024-bit，明文小端；输出 128 字节大写 hex）

    private static let rsaKey: SecKey? = {
        guard let nBytes = hexToBytes(RSA_N_HEX), nBytes.count == 128 else { return nil }
        var der = Data([0x30, 0x81, 0x89, 0x02, 0x81, 0x81, 0x00])
        der.append(contentsOf: nBytes)
        der.append(contentsOf: [0x02, 0x03, 0x01, 0x00, 0x01])
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA as String,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic as String,
        ]
        var err: Unmanaged<CFError>?
        return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &err)
    }()

    private static func hexToBytes(_ h: String) -> [UInt8]? {
        var out = [UInt8]()
        var idx = h.startIndex
        while idx < h.endIndex {
            let nxt = h.index(idx, offsetBy: 2, limitedBy: h.endIndex) ?? h.endIndex
            guard let b = UInt8(h[idx..<nxt], radix: 16) else { return nil }
            out.append(b)
            idx = nxt
        }
        return out
    }

    /// 明文按 little-endian 解释：128 字节缓冲 = 前导 0 + 逆序(payload)，再 SecKeyEncrypt(padding=None)
    private static func rsaLeHex(_ payload: [UInt8]) -> String {
        guard let key = rsaKey else { return "" }
        var buf = [UInt8](repeating: 0, count: 128)
        let rev = Array(payload.reversed())
        let n = min(rev.count, 128)
        if n > 0 { buf.replaceSubrange((128 - n)..<128, with: rev.prefix(n)) }
        var outBuf = [UInt8](repeating: 0, count: 128)
        var outLen = 128
        let st = SecKeyEncrypt(key, SecPadding(rawValue: 0), buf, 128, &outBuf, &outLen)
        guard st == errSecSuccess else { return "" }
        return outBuf.prefix(outLen).map { String(format: "%02X", $0) }.joined()
    }

    private static func encryptString(_ s: String, isBase64: Bool) -> String {
        var bytes = Array(s.utf8)
        if isBase64 { bytes = Array(Data(bytes).base64EncodedString().utf8) }
        return rsaLeHex(bytes)
    }

    // MARK: - di（设备指纹密文）

    private static func genIV() -> String {
        var s = String(format: "%02d", Int.random(in: 0..<100))
        s += String(Int64(Date().timeIntervalSince1970))
        s += "010"
        while s.count < 16 { s += "0" }
        return s
    }

    private static func diEncrypt(_ interface: String) -> String {
        var buf = Array(buildDiPlain(interface).utf8)
        if buf.count % 16 != 0 { buf += [UInt8](repeating: 0x20, count: 16 - buf.count % 16) }
        let iv = genIV()
        guard let ct = aesCbcEnc(buf, key: DI_KEY, iv: Array(iv.utf8)) else { return "" }
        let mid = Data(ct).base64EncodedString()
        let tail = String(BaiduApi.md5Hex(iv + "_" + mid + "_check").prefix(6))
        return iv + "_" + mid + "_" + tail
    }

    private static func aesCbcEnc(_ data: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let outCap = out.count
        let st: CCCryptorStatus = key.withUnsafeBytes { kp in
            iv.withUnsafeBytes { ip in
                data.withUnsafeBytes { dp in
                    out.withUnsafeMutableBytes { op in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                                kp.baseAddress, key.count, ip.baseAddress,
                                dp.baseAddress, data.count, op.baseAddress, outCap, &moved)
                    }
                }
            }
        }
        guard st == CCCryptorStatus(kCCSuccess) else { return nil }
        return Array(out.prefix(moved))
    }

    /// di 明文 = 40 个字段（39 + 尾空）用 \x01 连接、末尾再加 \x01
    private static func buildDiPlain(_ interface: String) -> String {
        let used = Prefs.diUsedTimes + 1
        Prefs.diUsedTimes = used
        let dk = diskKB()
        let fields: [String] = [
            "com.baidu.netdisk",                              // 0 packageName
            "13.40.0",                                         // 1 appVersion
            "9.9.13",                                          // 2 sdkVersion
            deviceModel(),                                     // 3 deviceModel
            UIDevice.current.systemVersion,                    // 4 systemVersion
            "ios",                                             // 5 systemType
            SAPICUID,                                          // 6 cuid
            "netdisk",                                         // 7 tpl
            "0",                                               // 8 sharedUidCount
            "",                                                // 9 sharedUids
            interface,                                         // 10 interface
            String(used),                                      // 11 usedTimes
            SAPI_UID,                                          // 12 currentLoginUid
            "WIFI",                                            // 13 getNetWorkStates
            "false",                                           // 14 currentAcbd
            "",                                                // 15 getWiFiInfo
            "",                                                // 16
            "ios",                                             // 17 deviceType
            "",                                                // 18
            "arm64",                                           // 19 cpuType
            String(memKB()),                                   // 20 memorySize (KB)
            String(dk.0),                                      // 21 diskSize (KB)
            String(dk.1),                                      // 22 freeDiskSize (KB)
            String(Int(ProcessInfo.processInfo.systemUptime)), // 23 systemUptime (s)
            "",                                                // 24
            "",                                                // 25
            ipv6Address(),                                     // 26 localIPAddress
            "iPhone",                                          // 27 deviceName
            "",                                                // 28 idfa
            "",                                                // 29 baiduMapCuid
            "",                                                // 30
            "",                                                // 31
            "",                                                // 32
            "",                                                // 33
            ZID,                                               // 34 zid
            "9.9.13",                                          // 35
            "",                                                // 36
            "1.8.10",                                          // 37 biometricSDKVersion
            TCUID,                                             // 38 tcuid
            "",                                                // 39 (trailing)
        ]
        return fields.joined(separator: "\u{01}") + "\u{01}"
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let m = Mirror(reflecting: info.machine).children.reduce("") { acc, el in
            guard let v = el.value as? Int8, v != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(v)))
        }
        return m.isEmpty ? "iPhone15,3" : m
    }

    private static func memKB() -> Int64 { Int64(ProcessInfo.processInfo.physicalMemory / 1024) }

    private static func diskKB() -> (Int64, Int64) {
        let attrs = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())) ?? [:]
        let total = ((attrs[.systemSize] as? NSNumber)?.int64Value ?? 0) / 1024
        let free = ((attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0) / 1024
        return (total, free)
    }

    private static func ipv6Address() -> String {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return "fe80::1" }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        var fallback = ""
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            guard let sa = p.pointee.ifa_addr else { continue }
            if sa.pointee.sa_family == UInt8(AF_INET6) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let s = String(cString: host)
                    if s.hasPrefix("fe80") { return s }
                    if fallback.isEmpty { fallback = s }
                }
            }
        }
        return fallback.isEmpty ? "fe80::1" : fallback
    }
}
