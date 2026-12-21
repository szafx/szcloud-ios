import SwiftUI
import UIKit

// 1.2.24: 深色模式 —— Color(hex:) 本体变 dynamic：浅色 hex 查 darkHexMap 得深色版（跟随 trait 自动切换），
// C 色板与全部分散色值自动双态；未在表内的 hex（品牌蓝/紫/橙/绿等）深色下保持原色。
private let darkHexMap: [UInt32: UInt32] = [
    // 文字系
    0x222936: 0xE8EBF1,   // textMain
    0x333C4D: 0xD5DBE5,   // textMid
    0x5A6474: 0xC3CAD6,
    0x8A94A6: 0x939CAD,   // textGray
    0x9097A5: 0x8B94A3,   // textHint
    0xA2ABBD: 0x8A93A4,   // textSub
    0xA9B2C3: 0x8891A1,
    0xB0B6C3: 0x6E7787,
    0xC6CCD7: 0x5B6373,   // textLight
    0xC8CDD8: 0x404958,
    0x030B1A: 0xE8EBF1,   // tabDark（选中态深字 → 深色模式变亮）
    0x333333: 0xD0D5DF,
    0x888888: 0x9AA1AD,
    0x999999: 0xA6ADB9,
    // 背景 / 分隔线 / 轨道
    0xE3E7EE: 0x2E3440,
    0xEEF0F4: 0x2A2F38,   // divider
    0xE8ECF2: 0x2B313B,   // progressTrack
    0xE3EAF0: 0x2E3540,
    0xF1F3F8: 0x252A33,
    0xF5F6F8: 0x1B1E24,   // sectionGray
    0xF3F4F9: 0x252A33,   // chipBg
    0xF3F8FF: 0x1E2A3B,   // selRow
    0xEEF3FB: 0x2A3040,   // avatarBg
    0xEAF4FF: 0x1F2A3C,
    0xEAF3FF: 0x1F2A3C,
    0xE9F1FF: 0x1F2A3C,   // btnLight
    0xF7F8FA: 0x1A1D22,
    0xFFF8E1: 0x39321F,   // clipBg
    0x8D6E63: 0xC9A79A,   // clipText
]

// 配色：与安卓 res 中硬编码色值一一对应（百度网盘风）
enum C {
    static let textMain = Color(hex: 0x222936)
    static let textMid = Color(hex: 0x333C4D)
    static let textSub = Color(hex: 0xA2ABBD)
    static let textGray = Color(hex: 0x8A94A6)
    static let textHint = Color(hex: 0x9097A5)
    static let textLight = Color(hex: 0xC6CCD7)
    static let link = Color(hex: 0x2689FF)
    static let brand = Color(hex: 0x06A7FF)
    static let fab = Color(hex: 0x4097FF)
    static let selRow = Color(hex: 0xF3F8FF)
    static let chipBg = Color(hex: 0xF3F4F9)
    static let divider = Color(hex: 0xEEF0F4)
    static let btnLight = Color(hex: 0xE9F1FF)
    static let badgeRed = Color(hex: 0xFF3672)
    static let teal = Color(hex: 0x00A88F)
    static let red = Color(hex: 0xE53935)
    static let orange = Color(hex: 0xF5A623)
    static let redErr = Color(hex: 0xE54545)
    static let blue2 = Color(hex: 0x2787FE)
    static let tabDark = Color(hex: 0x030B1A)
    static let clipBg = Color(hex: 0xFFF8E1)
    static let clipText = Color(hex: 0x8D6E63)
    static let avatarBg = Color(hex: 0xEEF3FB)
    static let bg = Color(UIColor { tc in tc.userInterfaceStyle == .dark ? UIColor(hex: 0x121418) : .white })
    static let sectionGray = Color(hex: 0xF5F6F8)
    static let progressTrack = Color(hex: 0xE8ECF2)
    // 1.2.24: 多选操作栏（浅灰底+深界限线，与底部导航区分）
    static let barBg = Color(UIColor { tc in tc.userInterfaceStyle == .dark ? UIColor(hex: 0x1A1D22) : UIColor(hex: 0xF7F8FB) })
    static let barBorder = Color(UIColor { tc in tc.userInterfaceStyle == .dark ? UIColor(hex: 0x505B6D) : UIColor(hex: 0xA9B3C4) })
    // 1.2.24: 筛选胶囊（选中：浅色=深底白字 / 深色=亮底深字）
    static let chipSelBg = Color(UIColor { tc in tc.userInterfaceStyle == .dark ? UIColor(hex: 0xE8EBF1) : UIColor(hex: 0x030B1A) })
    static let chipSelFg = Color(UIColor { tc in tc.userInterfaceStyle == .dark ? UIColor(hex: 0x121418) : .white })
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let dark = darkHexMap[hex] ?? hex
        self.init(UIColor { tc in
            UIColor(hex: tc.userInterfaceStyle == .dark ? dark : hex, alpha: CGFloat(alpha))
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255.0,
                  green: CGFloat((hex >> 8) & 0xff) / 255.0,
                  blue: CGFloat(hex & 0xff) / 255.0,
                  alpha: alpha)
    }
}

// 常用小组件
struct Hairline: View {
    var color: Color = C.divider
    var body: some View {
        Rectangle().fill(color).frame(height: 0.5)
    }
}

struct Icon: View {
    let name: String
    var size: CGFloat = 24
    var tint: Color? = nil
    var body: some View {
        let img = Image(name)
        if let tint = tint {
            img.renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size).foregroundColor(tint)
        } else {
            img.resizable().scaledToFit().frame(width: size, height: size)
        }
    }
}
