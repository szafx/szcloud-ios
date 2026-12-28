import SwiftUI
import UIKit

// MARK: - 形状

/// 顶部圆角卡片（底部弹层 bg_sheet：白、上圆角 16）
struct RoundedCornerShape: Shape {
    var radius: CGFloat = 16
    var corners: UIRectCorner = [.topLeft, .topRight]
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: corners,
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

// MARK: - 弹层/弹窗数据

struct AlertKind: Identifiable {
    let id = UUID()
    var title: String
    var message: String? = nil
    var input: String? = nil
    var placeholder: String? = nil
    var confirm: String
    var cancel: String? = nil
    var onConfirm: (() -> Void)? = nil
    var onConfirmInput: ((String) -> Void)? = nil
    var extra: String? = nil            // 1.2.24: 第三按钮（如「跳转本地」）
    var onExtra: (() -> Void)? = nil
}

enum SheetKind: Identifiable {
    case settings
    case coupon
    case playChoose(BFile)
    case sortSheet
    case filterSheet
    case fabSheet
    case uploadMode(files: [URL])
    case dirPicker(opera: String, items: [BFile])
    case clearTasks(ids: [String]?)
    case clearXlTasks(ids: [String]?)   // 1.2.47: 迅雷任务删除记录（对齐 clearTasks）
    case boostPicker
    case trial
    case xlTrial

    var id: String {
        switch self {
        case .settings: return "settings"
        case .coupon: return "coupon"
        case .playChoose(let f): return "playChoose-\(f.path)"
        case .sortSheet: return "sortSheet"
        case .filterSheet: return "filterSheet"
        case .fabSheet: return "fabSheet"
        case .uploadMode(let fs): return "uploadMode-\(fs.count)"
        case .dirPicker(let op, _): return "dirPicker-\(op)"
        case .clearTasks: return "clearTasks"
        case .clearXlTasks: return "clearXlTasks"
        case .boostPicker: return "boostPicker"
        case .trial: return "trial"
        case .xlTrial: return "xlTrial"
        }
    }
}

// MARK: - 通用小组件

/// 底部弹层 Chrome：标题居中 + 右上 ✕（48 高）
struct SheetChrome<Content: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(C.textMain)
                HStack {
                    Spacer()
                    Text("✕")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x9097A5))
                        .padding(12)
                        .contentShape(Rectangle())
                        .onTapGesture { onClose() }
                }
            }
            .frame(height: 48)
            content()
        }
        .frame(maxWidth: .infinity)
        // 白底 + 上圆角由 SheetLayer 的背景形状统一绘制（可延伸到安全区下）
    }
}

/// 多选底部操作栏的图标按钮（OpBtn：图标 24 + 文字 11）
struct OpButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            Icon(name: icon, size: 24, tint: C.textMid)
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(C.textMid)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { action() }
    }
}

/// 选择圈（bg_circle_off / bg_circle_on）
struct CircleCheck: View {
    let checked: Bool
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            if checked {
                Circle().fill(Color(hex: 0x2E8FFF))
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundColor(.white)
            } else {
                Circle().stroke(Color(hex: 0xC6CCD7), lineWidth: 1.6)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 主按钮（bg_btn_primary：蓝底白字、圆角 24 / 高 44）
struct PrimaryButton: View {
    let title: String
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Text(title)
            .font(.system(size: 15))
            .foregroundColor(disabled ? C.link : .white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(disabled ? C.btnLight : C.link)
            .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
            .contentShape(Rectangle())
            .onTapGesture { if !disabled { action() } }
    }
}

/// 次按钮（bg_btn_light：浅蓝底蓝字、圆角 24 / 高 44）
struct LightButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Text(title)
            .font(.system(size: 15))
            .foregroundColor(C.link)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(C.btnLight)
            .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
            .contentShape(Rectangle())
            .onTapGesture { action() }
    }
}

/// 锚点下拉菜单（白圆角卡 + 阴影；✓ 选中项蓝粗）——对应安卓 showCardMenu
struct AnchoredMenu: View {
    let items: [String]
    var icons: [String]? = nil
    var checkedIndex: Int = -1
    let onPick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<items.count, id: \.self) { i in
                HStack(spacing: 0) {
                    if let icons = icons, i < icons.count {
                        Icon(name: icons[i], size: 18, tint: C.textMid)
                        Text(items[i])
                            .font(.system(size: 14))
                            .foregroundColor(i == checkedIndex ? C.link : C.textMain)
                            .fontWeight(i == checkedIndex ? .bold : .regular)
                            .lineLimit(1)
                            .padding(.leading, 12)
                    } else {
                        Text((i == checkedIndex ? "✓ " : "") + items[i])
                            .font(.system(size: 15))
                            .foregroundColor(i == checkedIndex ? C.link : C.textMain)
                            .fontWeight(i == checkedIndex ? .bold : .regular)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16)
                .padding(.trailing, 18)
                .frame(height: 44)
                .contentShape(Rectangle())
                .onTapGesture { onPick(i) }
            }
        }
        .frame(minWidth: 150)
        .padding(.vertical, 4)
        .background(C.bg)
        .cornerRadius(12)
        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
    }
}

// MARK: - 系统分享/打开

enum ShareSheet {
    static func present(_ items: [Any]) {
        DispatchQueue.main.async {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let win = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
                  let root = win.rootViewController else { return }
            var top = root
            while let p = top.presentedViewController { top = p }
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let pop = vc.popoverPresentationController {
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
                pop.permittedArrowDirections = []
            }
            top.present(vc, animated: true)
        }
    }
}
