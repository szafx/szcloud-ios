import Foundation

/// 设置持久化（对应安卓 SharedPreferences "bdfast" + 播放器 "player"；此处统一走 UserDefaults）
enum Prefs {
    private static let d = UserDefaults.standard

    static var cookie: String {
        get { d.string(forKey: "cookie") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "cookie") }
    }
    /// 1.2.29: 登录方式 —— true = native 账号密码登录（app 会话，BaiduApi 用 iPhone UA）；
    /// false = WebView 网页登录（web 会话，Chrome UA）。见 NativeLogin。
    static var nativeLogin: Bool {
        get { d.bool(forKey: "nativeLogin") }
        set { d.set(newValue, forKey: "nativeLogin") }
    }
    /// native 登录 di 明文的 usedTimes 自增计数器
    static var diUsedTimes: Int {
        get { d.integer(forKey: "diUsedTimes") }
        set { d.set(newValue, forKey: "diUsedTimes") }
    }
    static var lastDir: String {
        get { d.string(forKey: "lastDir") ?? "/" }
        set { d.set(newValue, forKey: "lastDir") }
    }
    /// 1.2.44: 网盘 provider（"baidu" / "xunlei"）
    static var provider: String {
        get { d.string(forKey: "provider") ?? "baidu" }
        set { d.set(newValue, forKey: "provider") }
    }
    static var speedLimitKB: Int {
        get { d.integer(forKey: "limitKB") }
        set { d.set(newValue, forKey: "limitKB") }
    }
    static var sortKey: String {
        get { d.string(forKey: "sortKey") ?? "time" }
        set { d.set(newValue, forKey: "sortKey") }
    }
    static var sortAsc: Bool {
        get { d.bool(forKey: "sortAsc") }
        set { d.set(newValue, forKey: "sortAsc") }
    }
    static var cooldownUntil: Int64 {
        get { Int64(d.double(forKey: "cooldownUntil")) }
        set { d.set(Double(newValue), forKey: "cooldownUntil") }
    }
    static var boostUntil: Int64 {
        get { Int64(d.double(forKey: "boostUntil")) }
        set { d.set(Double(newValue), forKey: "boostUntil") }
    }
    static var mineCache: String {
        get { d.string(forKey: "mineCache") ?? "" }
        set { d.set(newValue, forKey: "mineCache") }
    }
    static var couponSync: String {
        get { d.string(forKey: "couponSync") ?? "" }
        set { d.set(newValue, forKey: "couponSync") }
    }
    static var localSortKey: String {
        get { d.string(forKey: "localSortKey") ?? "name" }
        set { d.set(newValue, forKey: "localSortKey") }
    }
    static var localSortAsc: Bool {
        get { d.object(forKey: "localSortAsc") == nil ? true : d.bool(forKey: "localSortAsc") }
        set { d.set(newValue, forKey: "localSortAsc") }
    }
    static var recentFiles: String {
        get { d.string(forKey: "recentFiles") ?? "[]" }
        set { d.set(newValue, forKey: "recentFiles") }
    }
    /// 1.2.24: 外观模式 "system" | "light" | "dark"
    static var appearance: String {
        get { d.string(forKey: "appearance") ?? "system" }
        set { d.set(newValue, forKey: "appearance") }
    }

    // ---- 播放器设置（对应安卓 player 专用 SharedPreferences） ----
    static func pBool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: "p_" + k) == nil ? def : d.bool(forKey: "p_" + k) }
    static func pSetBool(_ k: String, _ v: Bool) { d.set(v, forKey: "p_" + k) }
    static func pFloat(_ k: String, _ def: Float) -> Float { d.object(forKey: "p_" + k) == nil ? def : d.float(forKey: "p_" + k) }
    static func pSetFloat(_ k: String, _ v: Float) { d.set(v, forKey: "p_" + k) }
    static func pInt(_ k: String, _ def: Int) -> Int { d.object(forKey: "p_" + k) == nil ? def : d.integer(forKey: "p_" + k) }
    static func pSetInt(_ k: String, _ v: Int) { d.set(v, forKey: "p_" + k) }
    static func pLong(_ k: String, _ def: Int64) -> Int64 { d.object(forKey: "p_" + k) == nil ? def : Int64(d.double(forKey: "p_" + k)) }
    static func pSetLong(_ k: String, _ v: Int64) { d.set(Double(v), forKey: "p_" + k) }
    static func pString(_ k: String, _ def: String) -> String { d.string(forKey: "p_" + k) ?? def }
    static func pSetString(_ k: String, _ v: String) { d.set(v, forKey: "p_" + k) }

    // ---- 1.2.26: PCDN 预热缓存（fgid/uk/身份，跨重启复用） ----
    static var pcdnFgidCache: String {
        get { d.string(forKey: "pcdnFgidCache") ?? "" }
        set { d.set(newValue, forKey: "pcdnFgidCache") }
    }
    static var pcdnUk: String {
        get { d.string(forKey: "pcdnUk") ?? "" }
        set { d.set(newValue, forKey: "pcdnUk") }
    }
    static var signIdentity: String {
        get { d.string(forKey: "signIdentity") ?? "" }
        set { d.set(newValue, forKey: "signIdentity") }
    }
    /// 1.2.35: 短信验证码登录的「种子 BDUSS」——historylist 的 naHistoryBdussList 用它换 uid。
    /// 登录成功后自动保存（退出登录也不清，登录期间服务端会话仍有效）
    static var smsSeedBduss: String {
        get { d.string(forKey: "smsSeedBduss") ?? "" }
        set { d.set(newValue, forKey: "smsSeedBduss") }
    }
}
