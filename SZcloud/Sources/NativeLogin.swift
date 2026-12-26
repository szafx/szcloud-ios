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
    /// 1.2.35: 短信登录/安全验证用的 sf_zid（与 di 里 ZID 不同的设备值，抓包实证恒定）
    private static let SF_ZID = "dxDYsH_rwcF9bhCQ5Dn16R5Bt4tgSCYb12W6s09bBQvne7cvppveiF1IjHyemgM6czEE8pGOIwaA4lnxYDS40mQ"
    /// 1.2.35: authwidget HTTP 接口（参考 1.2.33 webview 抓包）用的 UA
    private static let UA_VERIFY = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    struct LoginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ m: String) { message = m }
    }

    /// 1.2.33: 400023（换设备/换账号 → 强制安全验证）→ 抛给 UI。
    /// 1.2.35: 改纯 HTTP 直连 authwidget 接口（get/send/check → loginProxy 的 xml → bduss），不再用 WebView。
    /// 注意：authwidget 接口必须带「同一登录会话的 cookie」（cuid/BAIDUID/logTraceID…），
    /// 不带 → /v3/api/auth/widget 回 110001 参数错误。
    struct VerifyRequest: Error, Identifiable {
        let id = UUID()
        let gotoUrl: String
        let authid: String
        let loginProxy: String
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

        // 1.2.33: 400023 → 抛 VerifyRequest（gotoUrl + authid + loginProxy + 本次登录会话的 cookie）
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
                let authid = queryValue(gu, "authid")
                let proxy = (data["loginProxy"] as? String) ?? ""
                throw VerifyRequest(gotoUrl: gu, authid: authid, loginProxy: proxy, cookies: ck)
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

    /// 1.2.35: "<iv>_<b64密文>_<md5尾6>" 封装（di / pis_di 共用；空格 pad 到 16 字节）
    private static func diSeal(_ plain: String) -> String {
        var buf = Array(plain.utf8)
        if buf.count % 16 != 0 { buf += [UInt8](repeating: 0x20, count: 16 - buf.count % 16) }
        let iv = genIV()
        guard let ct = aesCbcEnc(buf, key: DI_KEY, iv: Array(iv.utf8)) else { return "" }
        let mid = Data(ct).base64EncodedString()
        let tail = String(BaiduApi.md5Hex(iv + "_" + mid + "_check").prefix(6))
        return iv + "_" + mid + "_" + tail
    }

    private static func diEncrypt(_ interface: String, sms: Bool = false) -> String {
        diSeal(buildDiPlain(interface, sms: sms))
    }

    /// 1.2.35: 短信登录链的 pis_di = AES({"sf_zid": SF_ZID})（官方抓包解密所得）
    private static func pisDi() -> String {
        diSeal("{\"sf_zid\":\"\(SF_ZID)\"}")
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
    /// 1.2.35: sms=true 时切「短信登录 di」变体（抓包解密对照）：sharedUidCount=1、sharedUids=136597924、
    /// currentLoginUid 留空、zid=SF_ZID
    private static func buildDiPlain(_ interface: String, sms: Bool = false) -> String {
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
            sms ? "1" : "0",                                   // 8 sharedUidCount
            sms ? SAPI_UID : "",                               // 9 sharedUids
            interface,                                         // 10 interface
            String(used),                                      // 11 usedTimes
            sms ? "" : SAPI_UID,                               // 12 currentLoginUid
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
            sms ? SF_ZID : ZID,                                // 34 zid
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

// MARK: - 1.2.35: 400023 安全验证（authwidget HTTP 直连，无 WebView）

extension NativeLogin {
    /// 从 URL query 里取一个参数（如 authid）
    static func queryValue(_ urlStr: String, _ name: String) -> String {
        guard let comps = URLComponents(string: urlStr) else { return "" }
        return comps.queryItems?.first(where: { $0.name == name })?.value ?? ""
    }

    private static func verifyCookieHeader(_ v: VerifyRequest) -> String {
        v.cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    private static func widgetPost(_ v: VerifyRequest, _ body: [String: Any]) throws -> [String: Any] {
        guard let url = URL(string: "https://wappass.baidu.com/v3/api/auth/widget?bankcheck=1") else {
            throw LoginError("URL 非法")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(UA_VERIFY, forHTTPHeaderField: "User-Agent")
        req.setValue(v.gotoUrl, forHTTPHeaderField: "Referer")
        req.setValue(verifyCookieHeader(v), forHTTPHeaderField: "Cookie")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, t) = try send(makeSession(), req)
        guard let j = jdict(t) else { throw LoginError("安全验证响应异常") }
        return j
    }

    /// action=get → 返回打码手机号（methodsInfo 里的 mobile）
    static func verifyGet(_ v: VerifyRequest) throws -> String {
        let j = try widgetPost(v, [
            "tpl": "netdisk", "client": "ios", "clientfrom": "native", "authid": v.authid,
            "action": "get", "authScene": "login_force_verify", "callback": "",
            "authParams": ["supportThirdList": [], "upsms_tel": "", "dxmAuth": 0,
                           "clientPasskeysEnable": 0, "nfczid": ""],
            "lang": "zh_CN",
        ])
        let code = (j["code"] as? NSNumber)?.intValue ?? -1
        if code != 110000 { throw LoginError("安全验证初始化失败（\(code)）") }
        let data = (j["data"] as? [String: Any]) ?? [:]
        if let methods = data["methodsInfo"] as? [[String: Any]] {
            for m in methods {
                if let mm = m["methods"] as? [String: Any],
                   let mob = mm["mobile"] as? [String: Any],
                   let info = mob["info"] as? [String: Any],
                   let s = info["mobile"] as? String, !s.isEmpty {
                    return s
                }
            }
        }
        return ""
    }

    /// action=send → 发短信验证码
    static func verifySend(_ v: VerifyRequest) throws {
        let j = try widgetPost(v, [
            "tpl": "netdisk", "client": "ios", "clientfrom": "native", "authid": v.authid,
            "authField": "mobile", "authType": "check", "action": "send",
            "authParams": ["banktype": "", "type": "vcode", "secret": ""], "sup624": 1,
            "lang": "zh_CN",
        ])
        let code = (j["code"] as? NSNumber)?.intValue ?? -1
        if code != 110000 { throw LoginError("验证码发送失败（\(code)）") }
    }

    /// action=check → 成功后 GET loginProxy → xml 里 <bduss>/<ptoken> → 返回 app cookie
    static func verifyCheck(_ v: VerifyRequest, code: String) throws -> String {
        let j = try widgetPost(v, [
            "tpl": "netdisk", "client": "ios", "clientfrom": "native", "authid": v.authid,
            "authField": "mobile", "authType": "check", "action": "check",
            "authParams": ["sign": "", "channelId": "", "vcode": code, "upsms_tel": ""],
            "lang": "zh_CN",
        ])
        let rc = (j["code"] as? NSNumber)?.intValue ?? -1
        if rc != 110000 { throw LoginError("验证码错误或已过期（\(rc)）") }
        guard !v.loginProxy.isEmpty, let u = URL(string: v.loginProxy) else {
            throw LoginError("缺少 loginProxy")
        }
        var req = URLRequest(url: u)
        req.setValue(UA_VERIFY, forHTTPHeaderField: "User-Agent")
        req.setValue(verifyCookieHeader(v), forHTTPHeaderField: "Cookie")
        let (_, body) = try send(makeSession(), req)
        let bd = firstMatch(body, "<bduss>(.*?)</bduss>")
        let pt = firstMatch(body, "<ptoken>(.*?)</ptoken>")
        guard !bd.isEmpty else { throw LoginError("验证已通过但未取到 BDUSS") }
        Prefs.nativeLogin = true
        var parts = ["BDUSS=\(bd)"]
        if !pt.isEmpty { parts.append("PTOKEN=\(pt)") }
        parts.append("BAIDU_TPL=netdisk")
        parts.append("cuid=\(loginCuid())")
        parts.append("tcuid=\(TCUID)")
        return parts.joined(separator: "; ")
    }

    private static func firstMatch(_ s: String, _ pattern: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return "" }
        let ns = s as NSString
        if let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
            return ns.substring(with: m.range(at: 1))
        }
        return ""
    }
}

// MARK: - 1.2.35: 短信验证码登录（官方客户端同款）
// 抓包复刻：historylist(BDUSS→uid) → /v3/login/api/check → cap/init → POST /wp/api/login/sms（35 字段）
//   → 用户输码 → POST /wp/api/login + smsvc（33 字段）→ bduss/ptoken
// 关键点：username 固定 = RSA_le("encrypted_placeholder")（发码）/ RSA_le(b64("encrypted_placeholder"))（登录）
//         pis_di = AES({"sf_zid": SF_ZID})；di = sms 变体（interface=/wp/api/login/sms 或 /wp/api/login）

extension NativeLogin {
    struct SmsAccount: Identifiable {
        let id = UUID()
        let uid: String
        let displayName: String
        let maskedMobile: String
    }

    private static func smsFormPost(_ path: String, _ p: [String: String]) throws -> [String: Any] {
        var q = p
        q["sig"] = genSig(p)
        guard let url = URL(string: "https://wappass.baidu.com" + path) else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(q).data(using: .utf8)
        let (_, body) = try send(makeSession(), req)
        guard let j = jdict(body) else { throw LoginError("响应异常") }
        return j
    }

    /// historylist（naHistoryBdussList = 上次登录的 BDUSS）→ 最近登录账号（uid 供后续 check/send/login 用）
    static func smsHistory(seedBduss: String) throws -> [SmsAccount] {
        let ts = String(Int(Date().timeIntervalSince1970) - 3600)
        let hist = "[{\"loginType\":\"sms\",\"bduss\":\"\(seedBduss)\",\"time\":\"\(ts)\"}]"
        let j = try smsFormPost("/v3/api/login/historylist", [
            "client": "ios", "hasOneKeyLoginAbility": "true", "clientfrom": "native",
            "maskedMobile": "", "recentLoginUid": "", "nalogin": "1", "historyDowngrade": "1",
            "naHistoryBdussList": hist, "tpl": "netdisk",
        ])
        let data = (j["data"] as? [String: Any]) ?? [:]
        var out: [SmsAccount] = []
        for it in (data["historyList"] as? [[String: Any]]) ?? [] {
            let uid = (it["uid"] as? String) ?? ""
            if uid.isEmpty { continue }
            out.append(SmsAccount(uid: uid,
                                  displayName: (it["displayname"] as? String) ?? "",
                                  maskedMobile: (it["maskedMobile"] as? String) ?? ""))
        }
        return out
    }

    private static func smsCheckCall(uid: String) {
        _ = try? smsFormPost("/v3/login/api/check", [
            "client": "ios", "uid": uid, "time": String(Int(Date().timeIntervalSince1970)),
            "nalogin": "1", "type": "living",
            "tt": String(Int(Date().timeIntervalSince1970 * 1000)), "tpl": "netdisk",
        ])
    }

    /// 发短信验证码（/wp/api/login/sms，35 字段官方同款）
    static func smsSend(uid: String) throws {
        let sess = makeSession()
        let cap = try capInit(sess)
        smsCheckCall(uid: uid)
        let now = Date().timeIntervalSince1970
        var p: [String: String] = [
            "encryptedType": "living",
            "session_id": BaiduApi.md5Hex(UUID().uuidString + String(Int64(now * 1000))),
            "uid": uid, "logLoginType": "sdk_login", "zid": SF_ZID, "liveAbility": "1",
            "encryptedId": uid, "enableExternalWeb": "0", "sdk_version": "9.9.13", "lang": "zh-cn",
            "pis_di": pisDi(), "cuid": SAPICUID, "support_photo": "1", "svcd": "1",
            "k": cap.tk, "sdkversion": "9.9.13", "clientid": SAPICUID, "adapter": "3",
            "client": "ios", "vstrswitch": "1", "clientfrom": "native", "scanface": "1",
            "username": encryptString("encrypted_placeholder", isBase64: false),
            "isEncrypted": "1", "supFaceLogin": "1", "tpl": "netdisk", "appid": "1",
            "s": cap.ds, "cv": "170601", "t": String(Int64(now * 1000)), "nalogin": "1",
            "time": String(Int64(now)),
            "di": diEncrypt("https://wappass.baidu.com/wp/api/login/sms", sms: true),
            "app_version": "13.40.0", "alg": "v3",
        ]
        p["sig"] = genSig(p)
        guard let url = URL(string: "https://wappass.baidu.com/wp/api/login/sms") else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(p).data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body) else { throw LoginError("发码响应异常") }
        let ei = (j["errInfo"] as? [String: Any]) ?? [:]
        if "\(ei["no"] ?? "")" != "0" {
            throw LoginError("验证码发送失败（\(ei["no"] ?? "?")）")
        }
    }

    /// 验证码登录（/wp/api/login + smsvc，33 字段）→ 返回 app cookie
    static func smsLogin(uid: String, code: String) throws -> String {
        let sess = makeSession()
        let cap = try capInit(sess)
        let now = Date().timeIntervalSince1970
        var p: [String: String] = [
            "encryptedType": "living",
            "session_id": BaiduApi.md5Hex(UUID().uuidString + String(Int64(now * 1000))),
            "uid": uid, "logLoginType": "sdk_login", "liveAbility": "1", "encryptedId": uid,
            "enableExternalWeb": "0", "lang": "zh-cn", "pis_di": pisDi(), "svcd": "1",
            "sdkversion": "9.9.13", "adapter": "3", "client": "ios", "vstrswitch": "1",
            "clientfrom": "native", "scanface": "1",
            "username": encryptString("encrypted_placeholder", isBase64: true),
            "isEncrypted": "1", "supFaceLogin": "1", "tpl": "netdisk", "appid": "1",
            "cv": "170601", "t": String(Int64(now * 1000)), "time": String(Int64(now)),
            "nalogin": "1", "naLogin": "1", "needNaNextUrl": "1", "sms": "1", "smsvc": code,
            "di": diEncrypt("https://wappass.baidu.com/wp/api/login", sms: true),
            "app_version": "13.40.0", "alg": "v3",
        ]
        p["sig"] = genSig(p)
        guard let url = URL(string: "https://wappass.baidu.com/wp/api/login") else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(p).data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body) else { throw LoginError("登录响应异常") }
        let ei = (j["errInfo"] as? [String: Any]) ?? [:]
        let data = (j["data"] as? [String: Any]) ?? [:]
        let bduss = (data["bduss"] as? String) ?? ""
        guard "\(ei["no"] ?? "")" == "0", !bduss.isEmpty else {
            throw LoginError("验证码登录失败（\(ei["no"] ?? "?")）")
        }
        let ptoken = (data["ptoken"] as? String) ?? ""
        Prefs.nativeLogin = true
        var parts = ["BDUSS=\(bduss)"]
        if !ptoken.isEmpty { parts.append("PTOKEN=\(ptoken)") }
        parts.append("BAIDU_TPL=netdisk")
        parts.append("cuid=\(SAPICUID)")
        parts.append("tcuid=\(TCUID)")
        return parts.joined(separator: "; ")
    }

    // MARK: - 1.2.41: 手机号 + 短信验证码登录（官方「手机号登录」流程；新设备/换号不用先有历史登录）

    /// 发码：uid/encryptedId 置空，username = RSA_le(手机号明文)。
    /// PC 实测：RSA(手机号)+uid='' → errInfo 0「发送成功」；RSA(b64(手机号)) → 230051 手机号格式错误。
    static func smsSendPhone(_ phone: String) throws {
        let sess = makeSession()
        let cap = try capInit(sess)
        let now = Date().timeIntervalSince1970
        var p: [String: String] = [
            "encryptedType": "living",
            "session_id": BaiduApi.md5Hex(UUID().uuidString + String(Int64(now * 1000))),
            "uid": "", "logLoginType": "sdk_login", "zid": SF_ZID, "liveAbility": "1",
            "encryptedId": "", "enableExternalWeb": "0", "sdk_version": "9.9.13", "lang": "zh-cn",
            "pis_di": pisDi(), "cuid": SAPICUID, "support_photo": "1", "svcd": "1",
            "k": cap.tk, "sdkversion": "9.9.13", "clientid": SAPICUID, "adapter": "3",
            "client": "ios", "vstrswitch": "1", "clientfrom": "native", "scanface": "1",
            "username": encryptString(phone, isBase64: false),
            "isEncrypted": "1", "supFaceLogin": "1", "tpl": "netdisk", "appid": "1",
            "s": cap.ds, "cv": "170601", "t": String(Int64(now * 1000)), "nalogin": "1",
            "time": String(Int64(now)),
            "di": diEncrypt("https://wappass.baidu.com/wp/api/login/sms", sms: true),
            "app_version": "13.40.0", "alg": "v3",
        ]
        p["sig"] = genSig(p)
        guard let url = URL(string: "https://wappass.baidu.com/wp/api/login/sms") else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(p).data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body) else { throw LoginError("发码响应异常") }
        let ei = (j["errInfo"] as? [String: Any]) ?? [:]
        if "\(ei["no"] ?? "")" != "0" {
            throw LoginError("验证码发送失败（\(ei["no"] ?? "?") \(ei["msg"] as? String ?? "")）")
        }
    }

    /// 手机号 + 验证码 → 登录。username 编码两候选：先 RSA_le(b64(手机号))（与 /wp/api/login 的占位符流程、
    /// 密码登录一致），失败再试 RSA_le(手机号)（与发码步一致）。都失败时抛第一个（主猜测）的错误。
    static func smsLoginPhone(_ phone: String, code: String) throws -> String {
        var first = ""
        for isB64 in [true, false] {
            do {
                return try smsLoginPost(uid: "", username: encryptString(phone, isBase64: isB64), code: code)
            } catch let e as LoginError {
                if first.isEmpty { first = e.message }
            }
        }
        throw LoginError(first.isEmpty ? "验证码登录失败" : first)
    }

    /// /wp/api/login + smsvc 的公共 POST 与收尾（返回 app cookie）
    private static func smsLoginPost(uid: String, username: String, code: String) throws -> String {
        let sess = makeSession()
        _ = try capInit(sess)
        let now = Date().timeIntervalSince1970
        var p: [String: String] = [
            "encryptedType": "living",
            "session_id": BaiduApi.md5Hex(UUID().uuidString + String(Int64(now * 1000))),
            "uid": uid, "logLoginType": "sdk_login", "liveAbility": "1", "encryptedId": uid,
            "enableExternalWeb": "0", "lang": "zh-cn", "pis_di": pisDi(), "svcd": "1",
            "sdkversion": "9.9.13", "adapter": "3", "client": "ios", "vstrswitch": "1",
            "clientfrom": "native", "scanface": "1",
            "username": username,
            "isEncrypted": "1", "supFaceLogin": "1", "tpl": "netdisk", "appid": "1",
            "cv": "170601", "t": String(Int64(now * 1000)), "time": String(Int64(now)),
            "nalogin": "1", "naLogin": "1", "needNaNextUrl": "1", "sms": "1", "smsvc": code,
            "di": diEncrypt("https://wappass.baidu.com/wp/api/login", sms: true),
            "app_version": "13.40.0", "alg": "v3",
        ]
        p["sig"] = genSig(p)
        guard let url = URL(string: "https://wappass.baidu.com/wp/api/login") else { throw LoginError("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA_SAPI, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(p).data(using: .utf8)
        let (_, body) = try send(sess, req)
        guard let j = jdict(body) else { throw LoginError("登录响应异常") }
        let ei = (j["errInfo"] as? [String: Any]) ?? [:]
        let data = (j["data"] as? [String: Any]) ?? [:]
        let bduss = (data["bduss"] as? String) ?? ""
        guard "\(ei["no"] ?? "")" == "0", !bduss.isEmpty else {
            throw LoginError("验证码登录失败（\(ei["no"] ?? "?") \(ei["msg"] as? String ?? "")）")
        }
        let ptoken = (data["ptoken"] as? String) ?? ""
        Prefs.nativeLogin = true
        var parts = ["BDUSS=\(bduss)"]
        if !ptoken.isEmpty { parts.append("PTOKEN=\(ptoken)") }
        parts.append("BAIDU_TPL=netdisk")
        parts.append("cuid=\(SAPICUID)")
        parts.append("tcuid=\(TCUID)")
        return parts.joined(separator: "; ")
    }
}
