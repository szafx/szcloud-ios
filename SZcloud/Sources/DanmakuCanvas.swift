import UIKit
import SwiftUI

/// 一条弹幕（已解析）
struct DanmakuItem {
    let time: Double
    let mode: Int      // 1-3 滚动 / 4 底部固定 / 5 顶部固定
    let color: UInt32  // RGB
    let text: String
}

/// 解析弹幕 XML（dandanplay 格式：<d p="time,mode,color,...">text</d>）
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
            let color = UInt32(parts[2]) ?? 0xFFFFFF
            out.append(DanmakuItem(time: time, mode: mode, color: color, text: text))
        }
        out.sort { $0.time < $1.time }
        return out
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

/// 弹幕画布（CADisplayLink 驱动；滚动/顶部/底部三种模式；样式读 DanmakuSettings）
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
        let speed: CGFloat
        let born: CFTimeInterval
        let life: CFTimeInterval
        init(label: UILabel, mode: Int, x: CGFloat, width: CGFloat, speed: CGFloat, born: CFTimeInterval, life: CFTimeInterval) {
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
    private var lastProcessed = -1.0
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var rowBusyUntil: [CFTimeInterval] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        lastProcessed = -1
        rowBusyUntil.removeAll()
    }

    private var cfg: DanmakuConfig { DanmakuSettings.getConfig() }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTick == 0 ? 0 : CGFloat(min(0.1, now - lastTick))
        lastTick = now
        guard enabled, !items.isEmpty, let ct = currentTime else { return }
        let t = ct() + Double(timeOffsetMs) / 1000.0

        // seek 检测：时间大幅跳变 → 重置重扫
        if abs(t - lastProcessed) > 1.5 || t < lastProcessed - 0.2 {
            resetAll()
            nextIndex = lowerBound(t)
            lastProcessed = t
        }
        lastProcessed = t

        // 按时间投放
        while nextIndex < items.count && items[nextIndex].time <= t {
            spawn(items[nextIndex], now: now)
            nextIndex += 1
        }

        // 推进
        var i = 0
        while i < active.count {
            let a = active[i]
            var dead = false
            if a.mode == 1 || a.mode == 2 || a.mode == 3 {
                a.x -= a.speed * dt
                a.label.frame.origin.x = a.x
                if a.x + a.width < 0 { dead = true }
            } else {
                if now - a.born > a.life { dead = true }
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

    private func spawn(_ item: DanmakuItem, now: CFTimeInterval) {
        let c = cfg
        if active.count >= c.maxOnScreen { return }
        let scroll = item.mode == 1 || item.mode == 2 || item.mode == 3
        let top = item.mode == 5
        let bottom = item.mode == 4
        if scroll && !c.showScroll { return }
        if top && !c.showTop { return }
        if bottom && !c.showBottom { return }
        if !scroll && !top && !bottom { return }

        let baseFont: CGFloat = 17.0 * CGFloat(c.textScale) * max(0.7, bounds.height / 360.0)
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
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.withAlphaComponent(CGFloat(1.0 - c.transparency)),
        ]
        if c.styleMode == DanmakuConfig.STYLE_STROKE {
            attrs[.strokeColor] = UIColor.black.withAlphaComponent(CGFloat(1.0 - c.transparency * 0.5))
            attrs[.strokeWidth] = -4.0
        }

        let label = UILabel()
        label.attributedText = NSAttributedString(string: item.text, attributes: attrs)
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

        addSubview(label)

        if scroll {
            let dur = max(1.0, Double(c.durationMs) / 1000.0)
            let speed = (bounds.width + w) / CGFloat(dur)
            let area = bounds.height * CGFloat(c.scrollAreaRatio)
            let rowCount = max(1, Int(area / h))
            if rowBusyUntil.count < rowCount { rowBusyUntil = [CFTimeInterval](repeating: 0, count: rowCount) }
            var row = -1
            for r in 0..<rowCount where rowBusyUntil[r] <= now {
                row = r
                break
            }
            if row < 0 { row = Int.random(in: 0..<rowCount) }
            let enterTime = CFTimeInterval(w / speed) + 0.15
            rowBusyUntil[row] = now + enterTime
            let y = CGFloat(row) * h
            label.frame = CGRect(x: bounds.width, y: y, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: bounds.width, width: w, speed: speed, born: now, life: 0))
        } else if top {
            let life = CFTimeInterval(max(0.5, Double(c.fixedDurationMs) / 1000.0))
            let maxRows = max(1, Int(bounds.height * 0.4 / h))
            let row = pickStaticRow(maxRows: maxRows, now: now, life: life)
            label.frame = CGRect(x: (bounds.width - w) / 2, y: CGFloat(row) * h, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: label.frame.origin.x, width: w, speed: 0, born: now, life: life))
        } else {
            let life = CFTimeInterval(max(0.5, Double(c.fixedDurationMs) / 1000.0))
            let maxRows = max(1, Int(bounds.height * 0.3 / h))
            let row = pickStaticRow(maxRows: maxRows, now: now, life: life)
            label.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - h - CGFloat(row) * h, width: w, height: h)
            active.append(ActiveItem(label: label, mode: item.mode, x: label.frame.origin.x, width: w, speed: 0, born: now, life: life))
        }
    }

    private var staticRowsBusy: [CFTimeInterval] = []

    private func pickStaticRow(maxRows: Int, now: CFTimeInterval, life: CFTimeInterval) -> Int {
        if staticRowsBusy.count < maxRows { staticRowsBusy = [CFTimeInterval](repeating: 0, count: maxRows) }
        for r in 0..<maxRows where staticRowsBusy[r] <= now {
            staticRowsBusy[r] = now + life * 0.7
            return r
        }
        let r = Int.random(in: 0..<maxRows)
        staticRowsBusy[r] = now + life * 0.7
        return r
    }
}

/// SwiftUI 承载弹幕画布
struct DanmakuOverlay: UIViewRepresentable {
    let canvas: DanmakuCanvas
    func makeUIView(context: Context) -> DanmakuCanvas { canvas }
    func updateUIView(_ uiView: DanmakuCanvas, context: Context) {}
}
