import Foundation
import CryptoKit

struct MD5 {
    private var hasher = Insecure.MD5()
    mutating func update(_ bytes: [UInt8]) { hasher.update(data: Data(bytes)) }
    mutating func update(_ buf: [UInt8], _ off: Int, _ len: Int) {
        if len <= 0 { return }
        hasher.update(data: Data(buf[off..<(off + len)]))
    }
    func hex() -> String { hasher.finalize().map { String(format: "%02x", $0) }.joined() }
}

func sha1Hex(_ s: String) -> String {
    let d = Insecure.SHA1.hash(data: Data(s.utf8))
    return d.map { String(format: "%02x", $0) }.joined()
}

/// 「通用路线」= locatedownload 动态签名链（安卓 BaiduSign.java 的 1:1 移植）。
/// 指纹尽量逼真：UA/channel 用固定的安卓设备指纹（对齐荣耀 30 上实测可用的参数）；
/// deviceId 由本机持久化 UUID 派生（32 位大写 hex + "|0"，per-设备稳定）。
enum BaiduSign {
    static let APP_VERSION = "13.15.4"
    static let SAPI_SIGN_KEY = "0c2d71b9d3aee3947c59a7480df05e85"
    static let SAPI_UA = "tpl:netdisk;android_sapi_v9.0.0.0.3"

    /// 通用路线单个 Range 请求的最大跨度（非会员 CDN 上限 4MB）
    static let CHUNK: Int64 = 4 * 1024 * 1024

    // ---- 会话级缓存 ----
    private static let lock = NSLock()
    private static var cacheBduss: String? = nil
    private static var cacheUid: String? = nil
    private static var cacheSecret: String? = nil
    private static var cacheVip: String = ""
    private static var cacheAt: TimeInterval = 0
    private static let IDENTITY_TTL: TimeInterval = 30 * 60

    private static var dlinkCache: [String: String] = [:]
    private static var dlinkAt: [String: TimeInterval] = [:]
    private static let DLINK_TTL: TimeInterval = 60 * 60

    static func invalidate() {
        lock.lock(); defer { lock.unlock() }
        cacheBduss = nil; cacheUid = nil; cacheSecret = nil; cacheVip = ""; cacheAt = 0
        dlinkCache.removeAll(); dlinkAt.removeAll()
    }

    /// 只清直链缓存（用券加速成功后重取链用；保留 uid/secret 身份缓存）
    static func invalidateDlinkCache() {
        lock.lock(); defer { lock.unlock() }
        dlinkCache.removeAll(); dlinkAt.removeAll()
    }

    // ---- 设备指纹 ----
    static func model() -> String { "OXF-AN00" }
    static func release() -> String { "10" }

    static func appUa() -> String {
        "netdisk;\(APP_VERSION);\(model());android-android;\(release());JSbridge4.4.0;jointBridge;1.1.0;"
    }

    static func channel() -> String {
        "android_\(release())_\(model())_bd-netdisk_1"
    }

    /// deviceId：由本机持久化 UUID 派生（md5("bdfast|"+id).upper + "|0"）
    static func deviceId() -> String {
        var aid = Prefs.pString("uuid", "")
        if aid.isEmpty {
            aid = UUID().uuidString
            Prefs.pSetString("uuid", aid)
        }
        return BaiduApi.md5Hex("bdfast|" + aid).uppercased() + "|0"
    }

    // ---- 基础工具 ----
    static func md5Hex(_ s: String) -> String { BaiduApi.md5Hex(s) }

    /// 1.2.32: 对齐 Android URLEncoder 语义（保留 A-Za-z0-9 与 -._*~，其余 %XX）。
    /// 之前用 .alphanumerics 把 `_` `.` 也编码成 %5F/%2E → SAPI 签名的 base 串与服务端
    /// 规范化后的不一致 → getuinfo 在 iOS 上**永远** errno -2 110003「系统繁忙」
    /// （拿 PC quote() 风格/安卓 URLEncoder 风格重放同一请求立即 errno 0 → 实证是编码问题）。
    static func enc(_ s: String?) -> String {
        let v = s ?? ""
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*~")
        return v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
    }

    static func sortedForm(_ data: [String: String]) -> String {
        data.keys.sorted().map { "\(enc($0))=\(enc(data[$0] ?? ""))" }.joined(separator: "&")
    }

    static func rc4(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        var s = [Int](0..<256)
        var j = 0
        for i in 0..<256 {
            j = (j + s[i] + Int(key[i % key.count])) & 0xFF
            s.swapAt(i, j)
        }
        var out = [UInt8](repeating: 0, count: data.count)
        var i = 0; j = 0
        for k in 0..<data.count {
            i = (i + 1) & 0xFF
            j = (j + s[i]) & 0xFF
            s.swapAt(i, j)
            out[k] = data[k] ^ UInt8(s[(s[i] + s[j]) & 0xFF])
        }
        return out
    }

    static func cookieVal(_ cookie: String?, _ name: String) -> String {
        guard let cookie = cookie else { return "" }
        for part in cookie.split(separator: ";") {
            let t = part.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(name + "=") { return String(t.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }

    private static func baseParams(_ devId: String, _ bdstoken: String) -> [String: String] {
        var q: [String: String] = [:]
        q["devuid"] = devId
        q["cuid"] = devId
        q["freeisp"] = "0"
        q["queryfree"] = "2"
        q["apn_id"] = "0_0"
        q["app_id"] = "250528"
        q["clienttype"] = "1"
        q["version"] = APP_VERSION
        q["channel"] = ""
        q["bdstoken"] = bdstoken
        return q
    }

    // ---- 主流程 ----

    static func resolve(_ path: String) throws -> String {
        let cookie = BaiduApi.cookie
        let bduss = cookieVal(cookie, "BDUSS")
        if bduss.isEmpty { throw IOException("Cookie 缺少 BDUSS") }
        let devId = deviceId()

        lock.lock()
        if let cb = cacheBduss, cb != bduss {
            cacheUid = nil; cacheSecret = nil; cacheVip = ""; cacheAt = 0
            dlinkCache.removeAll(); dlinkAt.removeAll()
        }
        if let cached = dlinkCache[path], let at = dlinkAt[path], Date().timeIntervalSince1970 - at < DLINK_TTL {
            lock.unlock()
            return cached
        }
        lock.unlock()

        try ensureIdentity(cookie, bduss, devId)

        lock.lock()
        let uid = cacheUid ?? ""
        let secret = cacheSecret ?? ""
        let vip = cacheVip
        lock.unlock()

        let stamp = String(Int64(Date().timeIntervalSince1970))
        let rand = sha1Hex(sha1Hex(bduss) + uid + secret + stamp + devId)

        var q = baseParams(devId, md5Hex(bduss))
        q["method"] = "locatedownload"
        q["ver"] = "2.0"
        q["check_blue"] = "1"
        q["esl"] = "1"
        q["dtype"] = "0"
        q["ehps"] = "1"
        q["path"] = path
        q["channel"] = channel()
        q["time"] = stamp
        q["rand"] = rand
        q["use"] = "1"
        if !vip.isEmpty { q["vip"] = vip }

        BaiduApi.apiThrottleLight()
        let r = try BaiduApi.http("GET", "https://d.pcs.baidu.com/rest/2.0/pcs/file?" + sortedForm(q), ua: appUa())
        guard let j = BaiduApi.jdict(r.body) else { throw IOException("locatedownload 响应异常 (HTTP \(r.code))") }
        let ec = BaiduApi.i(j, "errno", BaiduApi.i(j, "error_code", 0))
        if ec != 0 {
            var msg = BaiduApi.s(j, "error_msg")
            if msg.isEmpty { msg = BaiduApi.s(j, "errmsg") }
            throw IOException("locatedownload errno=\(ec): \(msg)")
        }
        var picked = pickUrl(j)
        // 大文件限速：locatedownload 对超阈值文件返回 csl=80 慢速链接（~80KB/s）。
        // 官方播放器通道 origin=player 无 dlna 内容闸门、给 csl=1001（实测 ~1MB/s，快 10 倍+）。
        if !picked.url.isEmpty && picked.csl != "0" {
            var q2 = q
            q2["origin"] = "player"
            BaiduApi.apiThrottleLight()
            if let r2 = try? BaiduApi.http("GET", "https://d.pcs.baidu.com/rest/2.0/pcs/file?" + sortedForm(q2), ua: appUa()),
               let j2 = BaiduApi.jdict(r2.body),
               BaiduApi.i(j2, "errno", BaiduApi.i(j2, "error_code", 0)) == 0 {
                let p2 = pickUrl(j2)
                if !p2.url.isEmpty { picked = p2 }
            }
        }
        let best = picked.url
        if best.isEmpty { throw IOException("locatedownload 无可用直链") }
        lock.lock()
        dlinkCache[path] = best
        dlinkAt[path] = Date().timeIntervalSince1970
        lock.unlock()
        return best
    }

    /// 从 locatedownload 响应 urls[] 挑直链（跳过 encrypt=1 的 d2-ant 加密流），并返回其 csl 档位
    private static func pickUrl(_ j: [String: Any]) -> (url: String, csl: String) {
        var best = ""
        if let urls = BaiduApi.jarr(j["urls"]) {
            for it in urls {
                guard let o = BaiduApi.jdict(it) else { continue }
                if BaiduApi.i(o, "encrypt", 0) != 0 { continue }
                let u = BaiduApi.s(o, "url")
                if u.isEmpty { continue }
                if u.hasPrefix("https://") && u.contains("baidupcs.com") { return (u, cslOf(u)) }
                if best.isEmpty && u.hasPrefix("https://") { best = u }
            }
        }
        return (best, cslOf(best))
    }

    static func cslOf(_ u: String) -> String {
        guard let r = u.range(of: "csl=") else { return "" }
        return String(u[r.upperBound...].prefix(while: { $0 != "&" }))
    }

    /// PCDN 用：locatedownload 带 eck=1 + vip 拿内容加密密钥（encrypt_key / encrypt_key_list）。
    /// eck=1 是内容密钥的唯一开关；vip 必须带上（否则 31062 file name is invalid）。
    static func locateExt(_ path: String) throws -> [String: Any] {
        let cookie = BaiduApi.cookie
        let bduss = cookieVal(cookie, "BDUSS")
        if bduss.isEmpty { throw IOException("Cookie 缺少 BDUSS") }
        let devId = deviceId()
        try ensureIdentity(cookie, bduss, devId)
        lock.lock()
        let uid = cacheUid ?? ""
        let secret = cacheSecret ?? ""
        let vip = cacheVip
        lock.unlock()
        let stamp = String(Int64(Date().timeIntervalSince1970))
        let rand = sha1Hex(sha1Hex(bduss) + uid + secret + stamp + devId)
        var q = baseParams(devId, md5Hex(bduss))
        q["method"] = "locatedownload"
        q["ver"] = "2.0"
        q["check_blue"] = "1"
        q["esl"] = "1"
        q["dtype"] = "0"
        q["ehps"] = "1"
        q["path"] = path
        q["channel"] = channel()
        q["time"] = stamp
        q["rand"] = rand
        q["use"] = "1"
        q["eck"] = "1"
        q["vip"] = vip.isEmpty ? "0" : vip
        BaiduApi.apiThrottleLight()
        let r = try BaiduApi.http("GET", "https://d.pcs.baidu.com/rest/2.0/pcs/file?" + sortedForm(q), ua: appUa())
        guard let j = BaiduApi.jdict(r.body) else { throw IOException("locatedownload(eck) 响应异常 (HTTP \(r.code))") }
        return j
    }

    // 1.2.26: 身份缓存落盘（跨重启复用；30 分钟 TTL 内免重签 SAPI/report 三连）
    private static func loadIdentityFromDisk(_ bduss: String) -> Bool {
        let raw = Prefs.signIdentity
        if raw.isEmpty { return false }
        let parts = raw.components(separatedBy: "|")
        if parts.count < 5 { return false }
        if md5Hex(bduss) != parts[0] { return false }
        guard let at = TimeInterval(parts[4]), Date().timeIntervalSince1970 - at < IDENTITY_TTL else { return false }
        lock.lock()
        cacheBduss = bduss; cacheUid = parts[1]; cacheSecret = parts[2]; cacheVip = parts[3]; cacheAt = at
        lock.unlock()
        return true
    }
    private static func saveIdentityToDisk(_ bduss: String) {
        lock.lock()
        let v = md5Hex(bduss) + "|" + (cacheUid ?? "") + "|" + (cacheSecret ?? "") + "|" + cacheVip + "|" + String(cacheAt)
        lock.unlock()
        Prefs.signIdentity = v
    }

    private static func ensureIdentity(_ cookie: String, _ bduss: String, _ devId: String) throws {
        lock.lock()
        if cacheBduss == bduss, cacheUid != nil, cacheSecret != nil, Date().timeIntervalSince1970 - cacheAt < IDENTITY_TTL {
            lock.unlock()
            return
        }
        lock.unlock()
        if loadIdentityFromDisk(bduss) { return }   // 1.2.26: 落盘身份命中

        // 1) SAPI getuinfo → uid
        // 1.2.31: 失败不再抛错——locatedownload 实测不校验 rand（uid/secret 只参与 rand 计算）。
        // 该接口对部分账号/会话返回 110003 系统繁忙；以前在这里 throw 会把整条通用路线打死。
        var uid = ""
        do {
            var f: [String: String] = [:]
            f["bduss"] = bduss
            f["client"] = "android"
            f["tpl"] = "netdisk"
            f["appid"] = "1"
            f["app_version"] = APP_VERSION
            f["sdk_version"] = "9.0.0.0.3"
            f["sdkversion"] = "9.0.0.0.3"
            f["clientid"] = devId
            f["cuid"] = devId
            f["sig"] = md5Hex(sortedForm(f) + "&sign_key=" + SAPI_SIGN_KEY)
            BaiduApi.apiThrottleLight()
            let r1 = try BaiduApi.http("POST", "https://passport.baidu.com/v2/sapi/center/getuinfo",
                                       ua: SAPI_UA, postBody: sortedForm(f), timeout: 20)
            if let j = BaiduApi.jdict(r1.body) {
                uid = BaiduApi.s(j, "uid")
                if uid.isEmpty { uid = BaiduApi.s(j, "userid") }
                if uid == "0" { uid = "" }
            }
            if uid.isEmpty { diagLine("identity: getuinfo 无 uid → 继续(uid 空)") }
        } catch {
            uid = ""
            diagLine("identity: getuinfo 异常 → 继续(uid 空)")
        }

        // 2) vip_type（取不到则省略）
        var vip = ""
        do {
            var q = baseParams(devId, md5Hex(bduss))
            q["method"] = "uinfo"
            BaiduApi.apiThrottleLight()
            let rv = try BaiduApi.http("GET", "https://pan.baidu.com/rest/2.0/xpan/nas?" + sortedForm(q), ua: appUa(), timeout: 20)
            if let jv = BaiduApi.jdict(rv.body) {
                let v = BaiduApi.s(jv, "vip_type")
                if v == "0" || v == "1" || v == "2" { vip = v }
            }
        } catch { }

        // 3) report/user → uinfo → RC4(uid) 解 secret
        // 1.2.31: 非必需——该接口现对部分账号返回 errno -6（无 uinfo）。以前这里 throw → 通用路线全灭；
        // 实测 report/user 失败时 locatedownload 照样按动态签名发直链（rand 不校验）→ 失败就 secret 留空继续。
        var secret = ""
        if !uid.isEmpty {
            do {
                var q = baseParams(devId, md5Hex(bduss))
                q["channel"] = channel()
                q["action"] = "ANDROID_ACTIVE_FRONTDESK"
                q["timestamp"] = String(Int64(Date().timeIntervalSince1970 * 1000))
                if !vip.isEmpty { q["vip"] = vip }
                BaiduApi.apiThrottleLight()
                let r2 = try BaiduApi.http("GET", "https://pan.baidu.com/api/report/user?" + sortedForm(q), ua: appUa(), timeout: 20)
                if let j2 = BaiduApi.jdict(r2.body) {
                    let encUinfo = BaiduApi.s(j2, "uinfo")
                    if !encUinfo.isEmpty,
                       let raw = Data(base64Encoded: encUinfo, options: .ignoreUnknownCharacters) {
                        let out = rc4(Array(uid.utf8), [UInt8](raw))
                        secret = String(bytes: out, encoding: .utf8) ?? ""
                    }
                    if secret.isEmpty {
                        diagLine("identity: report/user 无 uinfo (errno \(BaiduApi.i(j2, "errno", 0))) → 继续(secret 空)")
                    }
                }
            } catch {
                secret = ""
                diagLine("identity: report/user 异常 → 继续(secret 空)")
            }
        }

        lock.lock()
        cacheBduss = bduss
        cacheUid = uid
        cacheSecret = secret
        cacheVip = vip
        cacheAt = Date().timeIntervalSince1970
        lock.unlock()
        saveIdentityToDisk(bduss)   // 1.2.26
    }

    /// 1.2.31: 通用路线身份降级诊断（写 Documents/Download/pcdn_diag.log，与 TaskManager.pcdnDiag 同文件）
    private static func diagLine(_ s: String) {
        let url = TaskManager.shared.downloadDir().appendingPathComponent("pcdn_diag.log")
        let line = "\(Int(Date().timeIntervalSince1970)) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
