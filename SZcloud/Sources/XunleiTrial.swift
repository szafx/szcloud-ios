import Foundation
import SwiftUI
import CommonCrypto

struct XlQuotaInfo {
    var package = ""
    var available = false
    var availableValue = 0
    var reason = ""
    var nextAt: Date? = nil
    var total = 0
    var used = 0
}

/// 迅雷「云盘高速下载试用」（12-25 逆向）：
/// - 两本账：安卓包 free_trail（cid Xp6vsxz_7IYVw2BB / ver 25.3.50.336）2 次/天 +
///   iOS 包 retrieve_trial_package（cid XoL5lqbDWNW0e7QA / ver 25.3.61）2 次/天 = 每天 4 次 × 60 秒
/// - 用 1 次后全局冷却 1 小时；每天 00:00(CST) 重置
/// - API：api-gateway-vip /api/v1/privilege/quotas(?privilege_codes=retrieve) 响应 data=AES 密文；
///   POST /api/v1/privilege/quotas/consume body=AES 密文；key16 = MD5(cid+ver+uid+rt)[:16].upper()，AES-128-CBC iv=key16
/// - 效果：consume 成功后 ~2.5-3 分钟窗口内 GET /files/{id}?usage=FETCH 返回 trial=2&hspu=1&ms=2097152 链（要 Chrome-34 UA）
final class XunleiTrialModel: ObservableObject {
    static let shared = XunleiTrialModel()

    static let CID_AND = "Xp6vsxz_7IYVw2BB"
    static let VER_AND = "25.3.50.336"
    static let CID_IOS = "XoL5lqbDWNW0e7QA"
    static let VER_IOS = "25.3.61"
    static let UA_AND = "ANDROID-com.xunlei.downloadprovider/25.3.50.336 netWorkType/5G appid/40 "
        + "deviceName/Xiaomi_M2004j7ac deviceModel/M2004J7AC OSVersion/12 protocolVersion/301 "
        + "platformVersion/10 sdkVersion/512000 Oauth2Client/0.9"
    static let UA_CHROME34 = "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/34.0.1847.131 Safari/537.36"
    static let VIP_BASE = "https://api-gateway-vip.xunlei.com"

    @Published var android: XlQuotaInfo? = nil
    @Published var ios: XlQuotaInfo? = nil
    @Published var loading = false
    @Published var busy = false
    @Published var lastMsg = ""
    @Published var trialUntil: Date? = nil
    private var lastRefreshAt: TimeInterval = 0

    private init() {}

    var windowActive: Bool {
        if let u = trialUntil { return u > Date() }
        return false
    }

    var remaining: Int { (android?.availableValue ?? 0) + (ios?.availableValue ?? 0) }

    var cooldownUntil: Date? {
        let cands = [android?.nextAt, ios?.nextAt].compactMap { $0 }
        return cands.filter { $0 > Date() }.max()
    }

    var statusText: String {
        if let u = trialUntil, u > Date() {
            return "试用中 剩 \(max(0, Int(u.timeIntervalSinceNow)))s"
        }
        if let cd = cooldownUntil { return "冷却 " + XunleiTrialModel.hms(cd) }
        if android == nil && ios == nil { return "—" }
        let n = remaining
        return n > 0 ? "可用 \(n) 次" : "今日已用完"
    }

    // MARK: - 配额查询

    /// 1.2.47: 30s 节流的静默刷新（传输页试用条 0.5s tick 调它；防每次 tick 都打两个 quotas 请求）
    func refreshIfStale() {
        let now = Date().timeIntervalSince1970
        if now - lastRefreshAt < 30 { return }
        lastRefreshAt = now
        refresh()
    }

    func refresh() {
        guard XunleiApi.isLoggedIn, !loading else { return }
        loading = true
        DispatchQueue.global().async {
            let a = try? self.fetchQuota(XunleiTrialModel.CID_AND, XunleiTrialModel.VER_AND)
            let i = try? self.fetchQuota(XunleiTrialModel.CID_IOS, XunleiTrialModel.VER_IOS)
            DispatchQueue.main.async {
                self.loading = false
                if let a = a { self.android = a }
                if let i = i { self.ios = i }
            }
        }
    }

    private func fetchQuota(_ cid: String, _ ver: String) throws -> XlQuotaInfo {
        let rt = String(Int(Date().timeIntervalSince1970))
        let k = XunleiTrialModel.key16(cid, ver, rt)
        let r = try XunleiApi.http("GET",
            XunleiTrialModel.VIP_BASE + "/api/v1/privilege/quotas?privilege_codes=retrieve&include_detail=true",
            headers: vipHeaders(cid, ver, rt), body: nil, timeout: 20)
        guard let j = XunleiApi.jdict(r.body) else { throw IOException("试用配额响应异常") }
        guard XunleiApi.jint(j, "code") == 0, let data = j["data"] as? String else {
            throw IOException("试用配额失败 \(XunleiApi.jstr(j, "message"))")
        }
        guard let plain = XunleiTrialModel.decryptB64(data, key: k), let q = XunleiApi.jdict(plain) else {
            throw IOException("试用配额解密失败")
        }
        var info = XlQuotaInfo()
        info.package = ((q["package_codes"] as? [Any])?.first as? String) ?? ""
        let p = ((q["privileges"] as? [[String: Any]])?.first) ?? [:]
        let av = (p["availability"] as? [String: Any]) ?? [:]
        let sm = (p["summary"] as? [String: Any]) ?? [:]
        info.available = (av["available"] as? Bool) ?? false
        info.availableValue = (av["available_value"] as? NSNumber)?.intValue ?? 0
        info.reason = (av["unavailable_reason"] as? String) ?? ""
        info.nextAt = XunleiTrialModel.parseCst((av["next_available_at"] as? String) ?? "")
        info.total = (sm["total_value"] as? NSNumber)?.intValue ?? 0
        info.used = (sm["used_value"] as? NSNumber)?.intValue ?? 0
        return info
    }

    private func vipHeaders(_ cid: String, _ ver: String, _ rt: String) -> [String: String] {
        return [
            "x-client-id": cid, "x-client-version": ver, "x-signature-time": rt,
            "authorization": "Bearer " + XunleiApi.accessToken, "user-agent": XunleiTrialModel.UA_AND,
            "x-guid": XunleiApi.deviceId, "x-device-id": XunleiApi.deviceId,
            "accept": "application/json;charset=UTF-8",
        ]
    }

    // MARK: - 扣一次（开 60 秒试用窗）

    func consume() {
        guard XunleiApi.isLoggedIn, !busy else { return }
        let pickAndroid: Bool
        if let a = android, a.available { pickAndroid = true }
        else if let i = ios, i.available { pickAndroid = false }
        else {
            if let cd = cooldownUntil {
                lastMsg = "冷却中，下次可用 " + XunleiTrialModel.hms(cd) + " 后"
            } else {
                lastMsg = "今日 4 次已用完，0 点重置"
            }
            return
        }
        busy = true
        lastMsg = ""
        DispatchQueue.global().async {
            do {
                let cid = pickAndroid ? XunleiTrialModel.CID_AND : XunleiTrialModel.CID_IOS
                let ver = pickAndroid ? XunleiTrialModel.VER_AND : XunleiTrialModel.VER_IOS
                let rt = String(Int(Date().timeIntervalSince1970))
                let k = XunleiTrialModel.key16(cid, ver, rt)
                let body: [String: Any] = [
                    "usage_id": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                    "action": "SINGLE_USE",
                    "idempotency_key": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                    "gcid": "", "report_mode": "INCREMENTAL", "user_id": XunleiApi.userId,
                    "privilege_code": "retrieve", "reported_value": 1, "guid": XunleiApi.deviceId,
                ]
                let enc = XunleiTrialModel.encryptB64(body, key: k)
                let r = try XunleiApi.http("POST", XunleiTrialModel.VIP_BASE + "/api/v1/privilege/quotas/consume",
                                           headers: self.vipHeaders(cid, ver, rt), body: enc, timeout: 20)
                let j = XunleiApi.jdict(r.body) ?? [:]
                let code = XunleiApi.jint(j, "code")
                DispatchQueue.main.async {
                    self.busy = false
                    if code == 0 {
                        // 1.2.47: 服务器试用窗口实际延续 ~2.5-3 分钟（12-25 实测，远超名义 60s）→ 本地窗口按 150s 算；
                        // 窗口外的 FETCH 链与 PLAY 等价，所以放宽无副作用
                        self.trialUntil = Date().addingTimeInterval(150)
                        self.lastMsg = "试用已开启：窗口内的下载走试用链（trial=2）"
                        AppModel.shared.showToast("迅雷试用已开启 60 秒")
                        XunleiManager.shared.applyTrialLinks()   // 正在跑的任务立刻换试用链
                    } else {
                        let m = XunleiApi.jstr(j, "message")
                        self.lastMsg = "扣量失败：" + (m.isEmpty ? "code \(code)" : m)
                    }
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.lastMsg = error.localizedDescription
                }
            }
        }
    }

    // MARK: - 加密工具

    static func key16(_ cid: String, _ ver: String, _ rt: String) -> String {
        String(BaiduApi.md5Hex(cid + ver + XunleiApi.userId + rt).prefix(16)).uppercased()
    }

    private static func aesCBC(_ data: [UInt8], key: [UInt8], iv: [UInt8], encrypt: Bool) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let outCap = out.count
        let st: CCCryptorStatus = key.withUnsafeBytes { kp in
            iv.withUnsafeBytes { ip in
                data.withUnsafeBytes { dp in
                    out.withUnsafeMutableBytes { op in
                        CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                                kp.baseAddress, key.count, ip.baseAddress,
                                dp.baseAddress, data.count, op.baseAddress, outCap, &moved)
                    }
                }
            }
        }
        guard st == CCCryptorStatus(kCCSuccess) else { return nil }
        return Array(out.prefix(moved))
    }

    static func encryptB64(_ obj: [String: Any], key: String) -> String {
        guard let raw = try? JSONSerialization.data(withJSONObject: obj), let kb = key.data(using: .utf8) else { return "" }
        var buf = Array(raw)
        let pad = 16 - (buf.count % 16)
        buf += [UInt8](repeating: UInt8(pad), count: pad)
        let keyArr = Array(kb)
        guard let ct = aesCBC(buf, key: keyArr, iv: keyArr, encrypt: true) else { return "" }
        return Data(ct).base64EncodedString()
    }

    static func decryptB64(_ s: String, key: String) -> String? {
        guard let ct = Data(base64Encoded: s), let kb = key.data(using: .utf8) else { return nil }
        let keyArr = Array(kb)
        guard let pt = aesCBC(Array(ct), key: keyArr, iv: keyArr, encrypt: false) else { return nil }
        var arr = pt
        if let last = arr.last {
            let pad = Int(last)
            if pad > 0 && pad <= 16 && pad <= arr.count { arr.removeLast(pad) }
        }
        return String(bytes: arr, encoding: .utf8)
    }

    static func parseCst(_ s: String) -> Date? {
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return f.date(from: s)
    }

    static func hms(_ d: Date) -> String {
        let s = max(0, Int(d.timeIntervalSinceNow))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}

// MARK: - 迅雷试用弹层（我的 → 迅雷试用）

struct XunleiTrialSheet: View {
    @ObservedObject var T = XunleiTrialModel.shared
    @ObservedObject var tick = Ticker.shared

    var body: some View {
        let _ = tick.n   // 0.5s 刷倒计时
        SheetChrome(title: "迅雷试用", onClose: { AppModel.shared.sheet = nil }) {
            VStack(alignment: .leading, spacing: 10) {
                Text("云盘高速下载 60 秒试用：安卓包 2 次/天 + iOS 包 2 次/天（共 4 次）。每次用后全局冷却 1 小时，每天 0 点重置。用后 60 秒内新开的下载任务走试用加速链。")
                    .font(.system(size: 12))
                    .foregroundColor(C.textSub)
                quotaRow("安卓包（free_trail）", T.android)
                quotaRow("iOS 包（retrieve_trial）", T.ios)
                if let u = T.trialUntil, u > Date() {
                    Text("试用进行中：剩余 \(max(0, Int(u.timeIntervalSinceNow))) 秒")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(C.teal)
                } else if let cd = T.cooldownUntil {
                    Text("冷却中：下次可用 " + XunleiTrialModel.hms(cd) + " 后")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(C.orange)
                }
                if !T.lastMsg.isEmpty {
                    Text(T.lastMsg)
                        .font(.system(size: 12))
                        .foregroundColor(C.textSub)
                }
                Button(action: { T.consume() }) {
                    Text(T.busy ? "处理中…" : "立即使用一次（开 60 秒试用）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(T.remaining > 0 && T.cooldownUntil == nil && !T.busy ? C.fab : C.fab.opacity(0.4))
                        .cornerRadius(22)
                }
                .disabled(T.remaining <= 0 || T.cooldownUntil != nil || T.busy)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
        }
        .onAppear { T.refresh() }
    }

    private func quotaRow(_ name: String, _ q: XlQuotaInfo?) -> some View {
        HStack {
            Text(name)
                .font(.system(size: 13))
                .foregroundColor(C.textMid)
            Spacer()
            if let q = q {
                let txt: String = q.available
                    ? "可用 \(q.availableValue)/\(q.total)"
                    : (q.reason == "COOLDOWN" ? "冷却中" : (q.reason.isEmpty ? "不可用" : q.reason)) + " \(q.used)/\(q.total)"
                Text(txt)
                    .font(.system(size: 13))
                    .foregroundColor(q.available ? C.teal : C.textSub)
            } else {
                Text(T.loading ? "加载中…" : "—")
                    .font(.system(size: 13))
                    .foregroundColor(C.textSub)
            }
        }
        .frame(height: 30)
    }
}
