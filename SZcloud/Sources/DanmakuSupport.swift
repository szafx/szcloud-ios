import Foundation

/// 弹幕设置（对齐安卓 DanmakuSetting；API 只走本机内置引擎 127.0.0.1:9322）
enum DanmakuSettings {
    /// 本机内置弹幕引擎（nodejs-mobile + danmu_api）
    static let BUILTIN_API_URL = "http://127.0.0.1:9322/87654321/api/v2/fongmi/danmaku?name={name}&episode={episode}"

    static var isLoad: Bool { Prefs.pBool("danmaku_load", true) }
    static func putLoad(_ v: Bool) { Prefs.pSetBool("danmaku_load", v); if v { putShow(true) } }
    /// 默认 false：网盘资源名混淆，不自动搜弹幕（用户要求）
    static var isAuto: Bool { Prefs.pBool("danmaku_auto", false) }
    static func putAuto(_ v: Bool) { Prefs.pSetBool("danmaku_auto", v) }
    static var apiUrl: String {
        get { let v = Prefs.pString("danmaku_api_url", BUILTIN_API_URL); return v.isEmpty ? BUILTIN_API_URL : v }
        set { Prefs.pSetString("danmaku_api_url", newValue) }
    }
    static var isShow: Bool { Prefs.pBool("danmaku_show", true) }
    static func putShow(_ v: Bool) { Prefs.pSetBool("danmaku_show", v) }

    static var textScale: Float {
        let stored = Prefs.pFloat("danmaku_text_scale", -1)
        if stored < 0 {
            let auto = autoTextScale()
            Prefs.pSetFloat("danmaku_text_scale", auto)
            return clampf(auto, 0.5, 3.0)
        }
        return clampf(stored, 0.5, 3.0)
    }
    static func putTextScale(_ v: Float) { Prefs.pSetFloat("danmaku_text_scale", clampf(v, 0.5, 3.0)) }
    static func autoTextScale() -> Float { 1.0 }

    static var transparency: Float { clampf(Prefs.pFloat("danmaku_transparency", 0.2), 0, 0.9) }
    static func putTransparency(_ v: Float) { Prefs.pSetFloat("danmaku_transparency", clampf(v, 0, 0.9)) }
    static var textBold: Bool { Prefs.pBool("danmaku_text_bold", false) }
    static func putTextBold(_ v: Bool) { Prefs.pSetBool("danmaku_text_bold", v) }
    static var styleMode: Int { Prefs.pInt("danmaku_style_mode", DanmakuConfig.STYLE_STROKE) }
    static func putStyleMode(_ v: Int) { Prefs.pSetInt("danmaku_style_mode", v) }
    static var colorMode: Int { Prefs.pInt("danmaku_color_mode", DanmakuConfig.COLOR_MODE_DEFAULT) }
    static func putColorMode(_ v: Int) { Prefs.pSetInt("danmaku_color_mode", v) }
    static var shadowTransparency: Float { clampf(Prefs.pFloat("danmaku_shadow_transparency", 0.1), 0, 0.9) }
    static func putShadowTransparency(_ v: Float) { Prefs.pSetFloat("danmaku_shadow_transparency", clampf(v, 0, 0.9)) }
    static var strokeWidthMultiplier: Float { clampf(Prefs.pFloat("danmaku_stroke_width_multiplier", 0.12), 0.05, 0.3) }
    static func putStrokeWidthMultiplier(_ v: Float) { Prefs.pSetFloat("danmaku_stroke_width_multiplier", clampf(v, 0.05, 0.3)) }
    static var projectionOffsetX: Float { clampf(Prefs.pFloat("danmaku_projection_offset_x", 0.08), 0.02, 0.15) }
    static func putProjectionOffsetX(_ v: Float) { Prefs.pSetFloat("danmaku_projection_offset_x", clampf(v, 0.02, 0.15)) }
    static var projectionOffsetY: Float { clampf(Prefs.pFloat("danmaku_projection_offset_y", 0.08), 0.02, 0.15) }
    static func putProjectionOffsetY(_ v: Float) { Prefs.pSetFloat("danmaku_projection_offset_y", clampf(v, 0.02, 0.15)) }
    static var projectionTransparency: Float { clampf(Prefs.pFloat("danmaku_projection_transparency", 0.2), 0, 0.9) }
    static func putProjectionTransparency(_ v: Float) { Prefs.pSetFloat("danmaku_projection_transparency", clampf(v, 0, 0.9)) }
    static var durationMs: Int64 { clamp(Prefs.pLong("danmaku_duration", 8000), 3000, 15000) }
    static func putDurationMs(_ v: Int64) { Prefs.pSetLong("danmaku_duration", clamp(v, 3000, 15000)) }
    static var fixedDurationMs: Int64 { clamp(Prefs.pLong("danmaku_fixed_duration", 5000), 2000, 10000) }
    static func putFixedDurationMs(_ v: Int64) { Prefs.pSetLong("danmaku_fixed_duration", clamp(v, 2000, 10000)) }
    static var timeOffsetMs: Int64 { clamp(Prefs.pLong("danmaku_time_offset", 0), -300000, 300000) }
    static func putTimeOffsetMs(_ v: Int64) { Prefs.pSetLong("danmaku_time_offset", clamp(v, -300000, 300000)) }
    static var maxOnScreen: Int { clampInt(Prefs.pInt("danmaku_max_on_screen", 150), 10, 500) }
    static func putMaxOnScreen(_ v: Int) { Prefs.pSetInt("danmaku_max_on_screen", clampInt(v, 10, 500)) }
    static var scrollAreaRatio: Float { clampf(Prefs.pFloat("danmaku_scroll_area_ratio", 0.3), 0.1, 1.0) }
    static func putScrollAreaRatio(_ v: Float) { Prefs.pSetFloat("danmaku_scroll_area_ratio", clampf(v, 0.1, 1.0)) }
    static var maxScrollLines: Int { clampInt(Prefs.pInt("danmaku_max_scroll_lines", 0), 0, 20) }
    static func putMaxScrollLines(_ v: Int) { Prefs.pSetInt("danmaku_max_scroll_lines", clampInt(v, 0, 20)) }
    static var maxTopLines: Int { clampInt(Prefs.pInt("danmaku_max_top_lines", 0), 0, 10) }
    static func putMaxTopLines(_ v: Int) { Prefs.pSetInt("danmaku_max_top_lines", clampInt(v, 0, 10)) }
    static var maxBottomLines: Int { clampInt(Prefs.pInt("danmaku_max_bottom_lines", 0), 0, 10) }
    static func putMaxBottomLines(_ v: Int) { Prefs.pSetInt("danmaku_max_bottom_lines", clampInt(v, 0, 10)) }
    static var lineSpacing: Float { clampf(Prefs.pFloat("danmaku_line_spacing", 1.4), 1.0, 2.0) }
    static func putLineSpacing(_ v: Float) { Prefs.pSetFloat("danmaku_line_spacing", clampf(v, 1.0, 2.0)) }
    static var scrollGapRatio: Float { clampf(Prefs.pFloat("danmaku_scroll_gap_ratio", 0), 0, 5) }
    static func putScrollGapRatio(_ v: Float) { Prefs.pSetFloat("danmaku_scroll_gap_ratio", clampf(v, 0, 5)) }
    static var showScroll: Bool { Prefs.pBool("danmaku_show_scroll", true) }
    static func putShowScroll(_ v: Bool) { Prefs.pSetBool("danmaku_show_scroll", v) }
    static var showTop: Bool { Prefs.pBool("danmaku_show_top", true) }
    static func putShowTop(_ v: Bool) { Prefs.pSetBool("danmaku_show_top", v) }
    static var showBottom: Bool { Prefs.pBool("danmaku_show_bottom", true) }
    static func putShowBottom(_ v: Bool) { Prefs.pSetBool("danmaku_show_bottom", v) }
    static var showReverse: Bool { Prefs.pBool("danmaku_show_reverse", true) }
    static func putShowReverse(_ v: Bool) { Prefs.pSetBool("danmaku_show_reverse", v) }
    static var showPositioned: Bool { Prefs.pBool("danmaku_show_positioned", true) }
    static func putShowPositioned(_ v: Bool) { Prefs.pSetBool("danmaku_show_positioned", v) }
    static var showSubtitle: Bool { Prefs.pBool("danmaku_show_subtitle", true) }
    static func putShowSubtitle(_ v: Bool) { Prefs.pSetBool("danmaku_show_subtitle", v) }
    static var showSpecial: Bool { Prefs.pBool("danmaku_show_special", true) }
    static func putShowSpecial(_ v: Bool) { Prefs.pSetBool("danmaku_show_special", v) }

    static func resetAppearance() {
        let c = DanmakuConfig.DEFAULT
        putTextScale(c.textScale); putTransparency(c.transparency); putTextBold(c.textBold)
        putStyleMode(c.styleMode); putShadowTransparency(c.shadowTransparency)
        putStrokeWidthMultiplier(c.strokeWidthMultiplier)
        putProjectionOffsetX(c.projectionOffsetXMultiplier); putProjectionOffsetY(c.projectionOffsetYMultiplier)
        putProjectionTransparency(c.projectionTransparency); putColorMode(c.colorMode)
    }
    static func resetTiming() {
        let c = DanmakuConfig.DEFAULT
        putDurationMs(c.durationMs); putFixedDurationMs(c.fixedDurationMs); putTimeOffsetMs(c.timeOffsetMs)
    }
    static func resetDensity() {
        let c = DanmakuConfig.DEFAULT
        putMaxOnScreen(c.maxOnScreen); putScrollAreaRatio(c.scrollAreaRatio); putScrollGapRatio(c.scrollGapRatio)
        putLineSpacing(c.lineSpacing); putMaxScrollLines(c.maxScrollLines)
        putMaxTopLines(c.maxTopLines); putMaxBottomLines(c.maxBottomLines)
    }
    static func resetDisplay() {
        let c = DanmakuConfig.DEFAULT
        putShowScroll(c.showScroll); putShowTop(c.showTop); putShowBottom(c.showBottom)
        putShowReverse(c.showReverse); putShowPositioned(c.showPositioned)
        putShowSubtitle(c.showSubtitle); putShowSpecial(c.showSpecial)
    }

    static func getConfig() -> DanmakuConfig {
        var c = DanmakuConfig.DEFAULT
        c.textScale = textScale; c.transparency = transparency; c.textBold = textBold
        c.styleMode = styleMode; c.shadowTransparency = shadowTransparency
        c.strokeWidthMultiplier = strokeWidthMultiplier
        c.projectionOffsetXMultiplier = projectionOffsetX; c.projectionOffsetYMultiplier = projectionOffsetY
        c.projectionTransparency = projectionTransparency; c.colorMode = colorMode
        c.durationMs = durationMs; c.fixedDurationMs = fixedDurationMs; c.timeOffsetMs = timeOffsetMs
        c.maxOnScreen = maxOnScreen; c.scrollAreaRatio = scrollAreaRatio; c.scrollGapRatio = scrollGapRatio
        c.lineSpacing = lineSpacing; c.maxScrollLines = maxScrollLines
        c.maxTopLines = maxTopLines; c.maxBottomLines = maxBottomLines
        c.showScroll = showScroll; c.showTop = showTop; c.showBottom = showBottom
        c.showReverse = showReverse; c.showPositioned = showPositioned
        c.showSubtitle = showSubtitle; c.showSpecial = showSpecial
        return c
    }
}

func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }
func clampInt(_ v: Int, _ lo: Int, _ hi: Int) -> Int { min(max(v, lo), hi) }
func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

/// 弹幕渲染配置（对齐 media3 ui.danmaku.DanmakuConfig 的字段语义）
struct DanmakuConfig {
    static let STYLE_NONE = 0
    static let STYLE_STROKE = 1
    static let STYLE_SHADOW = 2
    static let STYLE_PROJECTION = 3
    static let COLOR_MODE_DEFAULT = 0
    static let COLOR_MODE_COLORFUL = 1
    static let COLOR_MODE_GRADIENT = 2

    static let DEFAULT = DanmakuConfig(
        durationMs: 8000, fixedDurationMs: 5000, timeOffsetMs: 0,
        textScale: 1.0, transparency: 0.2, textBold: false,
        styleMode: STYLE_STROKE, shadowTransparency: 0.1,
        strokeWidthMultiplier: 0.12,
        projectionOffsetXMultiplier: 0.08, projectionOffsetYMultiplier: 0.08,
        projectionTransparency: 0.2, colorMode: COLOR_MODE_DEFAULT,
        maxOnScreen: 150, scrollAreaRatio: 0.3, scrollGapRatio: 0,
        lineSpacing: 1.4, maxScrollLines: 0, maxTopLines: 0, maxBottomLines: 0,
        showScroll: true, showTop: true, showBottom: true, showReverse: true,
        showPositioned: true, showSubtitle: true, showSpecial: true)

    var durationMs: Int64
    var fixedDurationMs: Int64
    var timeOffsetMs: Int64
    var textScale: Float
    var transparency: Float
    var textBold: Bool
    var styleMode: Int
    var shadowTransparency: Float
    var strokeWidthMultiplier: Float
    var projectionOffsetXMultiplier: Float
    var projectionOffsetYMultiplier: Float
    var projectionTransparency: Float
    var colorMode: Int
    var maxOnScreen: Int
    var scrollAreaRatio: Float
    var scrollGapRatio: Float
    var lineSpacing: Float
    var maxScrollLines: Int
    var maxTopLines: Int
    var maxBottomLines: Int
    var showScroll: Bool
    var showTop: Bool
    var showBottom: Bool
    var showReverse: Bool
    var showPositioned: Bool
    var showSubtitle: Bool
    var showSpecial: Bool
}

/// 弹幕候选（影视项目同名 bean；JSON 来自本机弹幕引擎 /api/v2/fongmi/danmaku）
struct Danmaku: Equatable, Hashable {
    var name: String = ""
    var url: String = ""
    var selected: Bool = false

    var displayName: String { name.isEmpty ? url : name }
    var isEmpty: Bool { url.isEmpty }
    var uri: URL? { isEmpty ? nil : URL(string: url) }

    static func arrayFrom(_ s: String) -> [Danmaku] {
        guard let data = s.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        var out: [Danmaku] = []
        for o in arr {
            let d = Danmaku(name: (o["name"] as? String) ?? "", url: (o["url"] as? String) ?? "", selected: false)
            if !d.isEmpty { out.append(d) }
        }
        return out
    }

    static func from(_ name: String, _ url: String) -> Danmaku {
        Danmaku(name: name, url: url, selected: false)
    }
}

/// 从本地文件名提取「片名 + 集数」（对齐 danmu_api fongmi 适配器的清洗规则）
enum DanmakuMatcher {
    private static let pSxxExx = try! NSRegularExpression(pattern: "[Ss](\\d{1,2})\\s*[Ee](\\d{1,4})")
    private static let pDi = try! NSRegularExpression(pattern: "第\\s*([零一二三四五六七八九十百零〇两\\d]+)\\s*[集期话話章回段篇]")
    private static let pEp = try! NSRegularExpression(pattern: "(?i)\\b[Ee][Pp]?\\.?\\s*(\\d{1,4})\\b")
    private static let pEpisode = try! NSRegularExpression(pattern: "(?i)Episode\\s*(\\d{1,4})")
    private static let pBracket = try! NSRegularExpression(pattern: "[\\[【(（](\\d{1,4})[\\]】)）]")
    private static let pTrail = try! NSRegularExpression(pattern: "(?:^|[\\s_\\-])(\\d{1,4})\\s*$")
    private static let tech: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: "(?i)(19|20)\\d{2}"),
        try! NSRegularExpression(pattern: "(?i)\\b(2160p|1080p|1080i|720p|480p|4k|8k|uhd|fhd|web-?dl|web-?rip|webrip|blu-?ray|bluray|bdrip|hdtv|remux|hdr|hdr10|dv|dovi|dolby|vision|x265|x264|h\\.?265|h\\.?264|hevc|avc|av1|10bit|8bit|60fps|aac|ac3|eac3|dts|dts-hd|truehd|flac|atmos|国语|粤语|中字|字幕|双语)\\b")
    ]

    /// 返回 [片名, 集数文本]
    static func parse(_ fileName: String) -> (name: String, episode: String) {
        var s = fileName.trimmingCharacters(in: .whitespaces)
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 6 {
            s = String(s[..<dot])
        }
        let ep = findEpisode(s)
        let name = cleanName(s)
        return (name, ep ?? "")
    }

    private static func firstGroup(_ re: NSRegularExpression, _ s: String) -> String? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func findEpisode(_ s: String) -> String? {
        if let g = firstGroup(pSxxExx, s) { return String(Int(g) ?? 0) }
        if let g = firstGroup(pDi, s) { return cn2num(g) }
        if let g = firstGroup(pEpisode, s) { return String(Int(g) ?? 0) }
        if let g = firstGroup(pEp, s) { return String(Int(g) ?? 0) }
        if let g = firstGroup(pBracket, s), let v = Int(g), v > 0, v < 4000 { return String(v) }
        if let g = firstGroup(pTrail, s), let v = Int(g), v > 0, v < 4000 { return String(v) }
        return nil
    }

    private static func cleanName(_ s: String) -> String {
        var n = s
        n = pSxxExx.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: " ")
        n = pDi.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: " ")
        n = pEpisode.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: " ")
        n = pEp.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: " ")
        n = n.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        n = n.replacingOccurrences(of: "【[^】]*】", with: " ", options: .regularExpression)
        n = n.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        n = n.replacingOccurrences(of: "（[^）]*）", with: " ", options: .regularExpression)
        for p in tech {
            n = p.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: " ")
        }
        n = n.replacingOccurrences(of: "[_.\\-~+]+", with: " ", options: .regularExpression)
        n = n.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        n = n.trimmingCharacters(in: .whitespaces)
        if n.isEmpty {
            n = s.replacingOccurrences(of: "[_.\\-~+]+", with: " ", options: .regularExpression)
            n = n.trimmingCharacters(in: .whitespaces)
        }
        return n
    }

    /// 中文数字 → 阿拉伯数字
    static func cn2num(_ cn: String) -> String {
        if cn.isEmpty { return "" }
        if cn.range(of: "^\\d+$", options: .regularExpression) != nil { return cn }
        var total = 0, num = 0
        let digits = "零〇一二三四五六七八九"
        for ch in cn {
            if let idx = digits.firstIndex(of: ch) {
                let d = digits.distance(from: digits.startIndex, to: idx)
                if d > 0 { num = d }
            } else if ch == "两" {
                num = 2
            } else if ch == "十" {
                total += (num == 0 ? 1 : num) * 10
                num = 0
            } else if ch == "百" {
                total += (num == 0 ? 1 : num) * 100
                num = 0
            }
        }
        return String(total + num)
    }
}
