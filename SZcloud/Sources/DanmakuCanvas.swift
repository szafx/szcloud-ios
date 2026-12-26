import UIKit
import SwiftUI

/// 一条弹幕（已解析）
struct DanmakuItem {
    let time: Double
    let mode: Int      // 1-3 滚动 / 4 底部固定 / 5 顶部固定
    let color: UInt32  // RGB
    let text: String
}

/// 解析弹幕 XML
/// 实际数据是 bilibili 8 字段格式：<d p="time,mode,字号,颜色,ctime,pool,uid,dmid">（danmu_api fongmi 接口）
/// 老 dandanplay 4 字段格式：<d p="time,mode,color,uid"> 也兼容。
enum DanmakuParser {
    static func parse(_ url: URL) -> [DanmakuItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let s = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var out: [DanmakuItem] = []
        let re = try! NSRegularExpression(pattern: "<d p=\"([^\"]+)\">([^<]*)</d>")
        let ns = s as NSString
        re.enumerateMatches(in: s, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m = m else { return }
            let p = ns.substring(with: m.range(at: 1))
            var text = ns.substring(with: m.range(at: 2))
            text = text.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
            let parts = p.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 4, !text.isEmpty else { return }
            let time = Double(parts[0]) ?? 0
            let mode = Int(parts[1]) ?? 1
            // bilibili 格式：time,mode,字号,颜色,…（颜色在 index 3，1.2.36 之前误读 index 2 字号 → 弹幕全黑）
            let color: UInt32 = parts.count >= 8
                ? (UInt32(parts[3]) ?? 0xFFFFFF)
                : (UInt32(parts[2]) ?? 0xFFFFFF)
            out.append(DanmakuItem(time: time, mode: mode, color: color, text: text))
        }
        out.sort { $0.time < $1.time }
        return out
    }
}

/// 弹幕文本标签：支持「描边层在下、实心填充在上」双绘制
/// （对齐安卓 DanmakuPainter.drawText 的 STROKE：先画 strokePaint 再画 fillPaint）
final class DanmakuLabel: UILabel {
    var strokeAttr: NSAttributedString?

    override func drawText(in rect: CGRect) {
        if let s = strokeAttr {
            s.draw(at: CGPoint(x: rect.minX, y: rect.minY))
        }
        super.drawText(in: rect)
    }
}

private extension UIColor {
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255.0,
                  green: CGFloat((argb >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(argb & 0xFF) / 255.0,
                  alpha: 1.0)
    }
}

/// 弹幕画布（CADisplayLink 驱动；**按媒体时间定位**：暂停即冻结、快进/倍速跟随，和视频完全同步。
/// 没空行就丢弃该条（不再随机塞行 → 不再叠在一起），行距/行数/显示区域/间隔都按设置走。
final class DanmakuCanvas: UIView {
    var items: [DanmakuItem] = [] { didSet { resetAll() } }
    var enabled = true { didSet { isHidden = !enabled } }
    var timeOffsetMs: Int64 = 0
    var currentTime: (() -> Double)?
    var isPlaying: (() -> Bool)?

    private final class ActiveItem {
        let label: UILabel
        let mode: Int
        var x: CGFloat
        let width: CGFloat
        let speed: CGFloat       // pt / 媒体秒
        let born: Double         // 媒体时间 spawn 时刻
        let life: Double         // 固定弹幕存活（媒体秒）
        init(label: UILabel, mode: Int, x: CGFloat, width: CGFloat, speed: CGFloat, born: Double, life: Double) {
            self.label = label
            self.mode = mode
            self.x = x
            self.width = width
            self.speed = speed
            self.born = born
            self.life = life
        }
    }

    private var active: [ActiveItem] = []
    private var nextIndex = 0
    private var lastRaw: Double = -1
    private var link: CADisplayLink?
    private var rowBusyUntil: [Double] = []
    private var smoothT: Double = 0
    private var lastWall: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 尺寸大幅变化（竖↔横 / 假横屏旋转）→ 清掉旧弹幕重来（旧标签字号是按旧高度算的）
    private var lastLayoutSize: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        let s = bounds.size
        if lastLayoutSize.width > 0 && (abs(s.width - lastLayoutSize.width) > 40 || abs(s.height - lastLayoutSize.height) > 40) {
            resetAll()
        }
        lastLayoutSize = s
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if link == nil {
                link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link?.add(to: .main, forMode: .common)
            }
        } else {
            link?.invalidate()
            link = nil
        }
    }

    private func resetAll() {
        for a in active { a.label.removeFromSuperview() }
        active.removeAll()
        nextIndex = 0
        lastRaw = -1
        rowBusyUntil.removeAll()
        staticRowsBusy.removeAll()
    }

    private var cfg: DanmakuConfig { DanmakuSettings.getConfig() }

    @objc private func tick(_ link: CADisplayLink) {
        guard enabled, !items.isEmpty, let ct = currentTime else { return }
        let now = link.timestamp
        let dt = lastWall == 0 ? 0 : min(0.1, now - lastWall)
        lastWall = now
        let raw = ct() + Double(timeOffsetMs) / 1000.0

        // 1.2.40: seek 检测只看 raw（mpv.position）自身的跳变。
        // 旧版拿插值后的 t 判「回退 0.2s」：暂停时 smoothT 回贴 raw（position 有 0.25s 滞后）就误判成 seek
        // → 全部弹幕被清空（用户 1.2.39 反馈：双击暂停弹幕消失 / 播放中突然整屏清零重滚）。
        if lastRaw >= 0 {
            let jump = raw - lastRaw
            if jump > 1.5 || jump < -0.5 {
                resetAll()
                nextIndex = lowerBound(raw)
                smoothT = raw
            }
        }
        lastRaw = raw

        // 平滑时钟：播放时按帧推进（mpv.position 只有 0.25s 粒度，直接用会 4fps 跳）；
        // 暂停/缓冲时冻结（isPlaying=false 时什么都不做 → 冻结在原地，不回贴不跳变）。
        let playing = isPlaying?() ?? true
        if playing {
            smoothT += dt
            let diff = raw - smoothT
            if diff > 0.4 || diff < -0.5 { smoothT = raw }   // 漂移过大才回贴
        }
        let t = smoothT

        // 按时间投放（暂停时 t 不动 → 不会继续投）
        while nextIndex < items.count && items[nextIndex].time <= t {
            spawn(items[nextIndex], at: t)
            nextIndex += 1
        }

        // 推进：位置完全由媒体时间 t 推出 → 暂停冻结、倍速同步（旧版用墙钟 dt，暂停还滚）
        var i = 0
        while i < active.count {
            let a = active[i]
            var dead = false
            if a.mode == 1 || a.mode == 2 || a.mode == 3 {
                let x = bounds.width - a.speed * CGFloat(max(0.0, t - a.born))
                a.x = x
                a.label.frame.origin.x = x
                if x + a.width < 0 { dead = true }
            } else {
                if t - a.born > a.life { dead = true }
            }
            if dead {
                a.label.removeFromSuperview()
                active.remove(at: i)
            } else {
                i += 1
            }
        }
    }

    private func lowerBound(_ t: Double) -> Int {
        var lo = 0
        var hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func spawn(_ item: DanmakuItem, at t: Double) {
        let c = cfg
        if active.count >= c.maxOnScreen { return }
        let scroll = item.mode == 1 || item.mode == 2 || item.mode == 3
        let top = item.mode == 5
        let bottom = item.mode == 4
        if scroll && !c.showScroll { return }
        if top && !c.showTop { return }
        if bottom && !c.showBottom { return }
        if !scroll && !top && !bottom { return }

        // 原来只 max(0.7, 高/360)：竖屏(932)时 ×2.59 → 44pt 巨字（用户 1.2.37 截图）；上限 clamp 1.3
        let baseFont: CGFloat = 17.0 * CGFloat(c.textScale) * max(0.7, min(1.3, bounds.height / 360.0))
        let font: UIFont = c.textBold
            ? UIFont.systemFont(ofSize: baseFont, weight: .bold)
            : UIFont.systemFont(ofSize: baseFont, weight: .medium)

        var color = UIColor(argb: item.color)
        switch c.colorMode {
        case DanmakuConfig.COLOR_MODE_COLORFUL:
            color = UIColor(hue: CGFloat.random(in: 0...1), saturation: 0.75, brightness: 1.0, alpha: 1.0)
        case DanmakuConfig.COLOR_MODE_GRADIENT:
            color = UIColor(hue: CGFloat.random(in: 0...1), saturation: 0.45, brightness: 1.0, alpha: 1.0)
        default:
            break
        }
        let label = DanmakuLabel()
        // 1.2.39: 对齐安卓 STROKE 渲染——描边层在下、实心填充在上；描边宽=字号×strokeWidthMultiplier(0.12)；
        // 亮色字配黑描边 / 暗色字配白描边（安卓 computeShadowColor）。
        // 旧版用 UIKit 负 strokeWidth -4.0：又细又盖在字面上 → 看起来「不实心」。
        if c.styleMode == DanmakuConfig.STYLE_STROKE {
            var rr: CGFloat = 1, gg: CGFloat = 1, bb: CGFloat = 1, aa: CGFloat = 1
            color.getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
            let lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb
            let strokeUIColor = lum < 0.5 ? UIColor.white : UIColor.black
            let pct = CGFloat(c.strokeWidthMultiplier) * 100.0   // NSStrokeWidth 按字号百分比；正数=只描边
            label.strokeAttr = NSAttributedString(string: item.text, attributes: [
                .font: font,
                .strokeColor: strokeUIColor.withAlphaComponent(CGFloat(1.0 - c.transparency)),
                .strokeWidth: pct,
            ])
        }
        label.attributedText = NSAttributedString(string: item.text, attributes: [
            .font: font,
            .foregroundColor: color.withAlphaComponent(CGFloat(1.0 - c.transparency)),
        ])
        if c.styleMode == DanmakuConfig.STYLE_SHADOW || c.styleMode == DanmakuConfig.STYLE_PROJECTION {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = Float(1.0 - c.shadowTransparency)
            label.layer.shadowOffset = c.styleMode == DanmakuConfig.STYLE_PROJECTION
                ? CGSize(width: 2.5, height: 2.5) : CGSize(width: 1.2, height: 1.2)
            label.layer.shadowRadius = 1.0
        }
        label.sizeToFit()
        let w = label.bounds.width
        let h = label.bounds.height
        guard w > 0, h > 0, bounds.width > 0 else { return }
        let rowH = h * CGFloat(c.lineSpacing)
        addSubview(label)

        if scroll {
            let dur = max(1.0, Double(c.durationMs) / 1000.0)
            let speed = (bounds.width + w) / CGFloat(dur)
            let area = bounds.height * CGFloat(c.scrollAreaRatio)
            var rowCount = max(1, Int(area / rowH))
            if c.maxScrollLines > 0 { rowCount = min(rowCount, c.maxScrollLines) }
            if rowBusyUntil.count < rowCount { rowBusyUntil = [Double](repeating: 0, count: rowCount) }
            var row = -1
            for r in 0..<rowCount where rowBusyUntil[r] <= t {
                row = r
                break
            }
            // 没有空行 → 丢弃这条（旧版随机塞行 → 叠在一起看不清）
            if row < 0 {
                label.removeFromSuperview()
                return
            }
            let enterTime = Double(w / speed) + 0.15
            rowBusyUntil[row] = t + enterTime + Double(c.scrollGapRatio) * 0.4
            label.frame = CGRect(x: bounds.width, y: CGFloat(row) * rowH, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: bounds.width, width: w, speed: speed, born: t, life: 0))
        } else if top {
            let life = max(0.5, Double(c.fixedDurationMs) / 1000.0)
            var maxRows = max(1, Int(bounds.height * 0.4 / rowH))
            if c.maxTopLines > 0 { maxRows = min(maxRows, c.maxTopLines) }
            let row = pickStaticRow(maxRows: maxRows, at: t, life: life)
            label.frame = CGRect(x: (bounds.width - w) / 2, y: CGFloat(row) * rowH, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: label.frame.origin.x, width: w, speed: 0, born: t, life: life))
        } else {
            let life = max(0.5, Double(c.fixedDurationMs) / 1000.0)
            var maxRows = max(1, Int(bounds.height * 0.3 / rowH))
            if c.maxBottomLines > 0 { maxRows = min(maxRows, c.maxBottomLines) }
            let row = pickStaticRow(maxRows: maxRows, at: t, life: life)
            label.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - h - CGFloat(row) * rowH, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: label.frame.origin.x, width: w, speed: 0, born: t, life: life))
        }
    }

    private var staticRowsBusy: [Double] = []

    private func pickStaticRow(maxRows: Int, at t: Double, life: Double) -> Int {
        if staticRowsBusy.count < maxRows { staticRowsBusy = [Double](repeating: 0, count: maxRows) }
        for r in 0..<maxRows where staticRowsBusy[r] <= t {
            staticRowsBusy[r] = t + life * 0.7
            return r
        }
        let r = Int.random(in: 0..<maxRows)
        staticRowsBusy[r] = t + life * 0.7
        return r
    }
}

/// SwiftUI 承载弹幕画布
struct DanmakuOverlay: UIViewRepresentable {
    let canvas: DanmakuCanvas
    func makeUIView(context: Context) -> DanmakuCanvas { canvas }
    func updateUIView(_ uiView: DanmakuCanvas, context: Context) {}
}
