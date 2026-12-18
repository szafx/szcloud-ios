import SwiftUI
import UIKit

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
    static let bg = Color.white
    static let sectionGray = Color(hex: 0xF5F6F8)
    static let progressTrack = Color(hex: 0xE8ECF2)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255.0,
                  green: Double((hex >> 8) & 0xff) / 255.0,
                  blue: Double(hex & 0xff) / 255.0,
                  opacity: alpha)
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
