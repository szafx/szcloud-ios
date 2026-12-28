import SwiftUI
import UIKit

/// 根界面：四 tab（网盘/传输/本地/我的）+ 底部导航 + 全局覆盖层（Toast / Alert / 弹层 / 解压 / 上传）
struct ContentView: View {
    @ObservedObject var M = AppModel.shared
    @State private var booted = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    NetPage().opacity(M.tab == 0 ? 1 : 0).allowsHitTesting(M.tab == 0)
                    TransferPage().opacity(M.tab == 1 ? 1 : 0).allowsHitTesting(M.tab == 1)
                    LocalPage().opacity(M.tab == 2 ? 1 : 0).allowsHitTesting(M.tab == 2)
                    MinePage().opacity(M.tab == 3 ? 1 : 0).allowsHitTesting(M.tab == 3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                BottomNav()
            }
            .background(C.bg.ignoresSafeArea())

            ToastLayer()
            AlertLayer()
            SheetLayer()
            ExtractLayer()
            UploadLayer()
            UpdateLayer()   // 1.2.47: 应用内更新下载进度弹窗
            ShareLayer()
            SharePromptLayer()
            XunleiShareLayer()   // 1.2.44: 迅雷分享页
        }
        .fullScreenCover(item: $M.playerRoute) { r in
            PlayerScreen(spec: r.spec)
        }
        .preferredColorScheme(M.colorSchemeOverride)   // 1.2.24: 外观（跟随系统/浅色/深色）
        .fullScreenCover(isPresented: $M.showLogin) {
            LoginScreen()
        }
        .onAppear { boot() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            AppModel.shared.checkClipboardShare()   // 1.2.21: 回前台查剪贴板分享链接
        }
    }

    private func boot() {
        if booted { return }
        booted = true
        BaiduApi.cookie = Prefs.cookie
        XunleiApi.loadToken()                                  // 1.2.44: 迅雷云盘登录态
        XunleiModel.shared.loggedIn = XunleiApi.isLoggedIn
        NodeEngine.shared.start()
        Notifications.requestAuth()
        _ = TaskManager.shared
        _ = Ticker.shared
        AppModel.shared.switchTab(0)
        AppModel.shared.loadDir(AppModel.shared.currentPath)
        AppModel.shared.checkAccountAsync(false)
        if BaiduApi.cookie.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if AppModel.shared.sheet == nil { AppModel.shared.sheet = .settings }
            }
        }
    }
}

// MARK: - 底部导航（4 tab，选中深色加粗 / 未选中灰）

struct BottomNav: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(C.barBorder).frame(height: 1)   // 1.2.24: 界限线加深加粗（0.5→1pt），与内容区/多选操作栏明确分开
            HStack(spacing: 0) {
                item(0, "ic_nav_files", "网盘")
                item(1, "ic_v_transfer", "传输")
                item(2, "ic_nav_local", "本地")
                item(3, "ic_nav_mine", "我的")
            }
            .frame(height: 52)
        }
        .background(C.bg)
    }

    private func item(_ idx: Int, _ icon: String, _ label: String) -> some View {
        let on = M.tab == idx
        return VStack(spacing: 1) {
            Icon(name: icon, size: 24, tint: on ? C.textMain : C.textSub)
            Text(label)
                .font(.system(size: 10))
                .fontWeight(on ? .bold : .regular)
                .foregroundColor(on ? C.textMain : C.textSub)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { M.switchTab(idx) }
    }
}

// MARK: - Toast 轻提示

struct ToastLayer: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        Group {
            if let t = M.toast {
                VStack {
                    Spacer()
                    Text(t.text)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.78))
                        .cornerRadius(8)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 96)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: M.toast?.id)
    }
}

// MARK: - 通用确认/输入弹窗（AlertDialog 风）

struct AlertLayer: View {
    @ObservedObject var M = AppModel.shared
    @State private var inputText = ""
    @State private var lastAlertId: UUID? = nil

    var body: some View {
        Group {
            if let a = M.alert {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                        .onTapGesture { }
                    VStack(spacing: 0) {
                        Text(a.title)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(C.textMain)
                            .multilineTextAlignment(.center)
                            .padding(.top, 22)
                            .padding(.horizontal, 22)
                        if let msg = a.message {
                            // 1.2.24: 短消息用普通 Text（紧凑，解压弹窗同款；ScrollView 会撑满 300pt 留大片空白）；长消息才滚动
                            if msg.count > 160 {
                                ScrollView {
                                    Text(msg)
                                        .font(.system(size: 13))
                                        .foregroundColor(Color(hex: 0x5A6474))
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity)
                                }
                                .frame(maxHeight: 300)
                                .padding(.top, 14)
                                .padding(.horizontal, 22)
                            } else {
                                Text(msg)
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(hex: 0x5A6474))
                                    .multilineTextAlignment(.center)
                                    .padding(.top, 14)
                                    .padding(.horizontal, 22)
                            }
                        }
                        if a.input != nil {
                            TextField(a.placeholder ?? "", text: $inputText)
                                .font(.system(size: 14))
                                .foregroundColor(C.textMain)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(C.chipBg)
                                .cornerRadius(8)
                                .padding(.top, 14)
                                .padding(.horizontal, 22)
                        }
                        Hairline().padding(.top, 18)
                        if let extra = a.extra {
                            // 1.2.24: 三按钮弹窗（取消 | 确认 | 第三按钮，解压弹窗同款白卡）
                            HStack(spacing: 0) {
                                if let cancel = a.cancel {
                                    Text(cancel)
                                        .font(.system(size: 15))
                                        .foregroundColor(Color(hex: 0x5A6474))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .contentShape(Rectangle())
                                        .onTapGesture { M.alert = nil }
                                    Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                                }
                                Text(a.confirm)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(C.link)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                                    .onTapGesture { confirm(a) }
                                Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                                Text(extra)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(C.link)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        M.alert = nil
                                        a.onExtra?()
                                    }
                            }
                        } else if let cancel = a.cancel {
                            HStack(spacing: 0) {
                                Text(cancel)
                                    .font(.system(size: 15))
                                    .foregroundColor(Color(hex: 0x5A6474))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                                    .onTapGesture { M.alert = nil }
                                Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                                Text(a.confirm)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(C.link)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                                    .onTapGesture { confirm(a) }
                            }
                        } else {
                            Text(a.confirm)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(C.link)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture { confirm(a) }
                        }
                    }
                    .frame(width: 300)
                    .background(C.bg)
                    .cornerRadius(14)
                }
                .onAppear {
                    if lastAlertId != a.id {
                        lastAlertId = a.id
                        inputText = a.input ?? ""
                    }
                }
            }
        }
    }

    private func confirm(_ a: AlertKind) {
        M.alert = nil
        if let cb = a.onConfirmInput { cb(inputText) }
        else { a.onConfirm?() }
    }
}

// MARK: - 底部弹层宿主

struct SheetLayer: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        ZStack {
            if let s = M.sheet {
                switch s {
                case .clearTasks(let ids):
                    ClearTasksDialog(ids: ids)
                case .clearXlTasks(let ids):
                    ClearXlTasksDialog(ids: ids)
                case .uploadMode(let files):
                    UploadModeDialog(files: files)
                case .boostPicker:
                    BoostPickerDialog()
                default:
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(0.35).ignoresSafeArea()
                            .onTapGesture { M.sheet = nil }
                        SheetBody(kind: s)
                            .id(s.id)
                            .background(
                                RoundedCornerShape(radius: 16, corners: [.topLeft, .topRight])
                                    .fill(C.bg)
                                    .ignoresSafeArea(edges: .bottom)
                            )
                            .transition(.move(edge: .bottom))
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: M.sheet?.id)
    }
}

// MARK: - 解压弹窗层（进度 / 密码 / 完成）

struct ExtractLayer: View {
    @ObservedObject var em = ExtractManager.shared
    @State private var pwText = ""

    var body: some View {
        ZStack {
            if em.visible { progressBox }
            if let p = em.pwPrompt { passwordBox(p) }
            if let f = em.finish { finishBox(f) }
        }
    }

    private var progressBox: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text(em.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(C.textMain)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let p = em.pct {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0xE3EAF0)).frame(height: 8)
                            RoundedRectangle(cornerRadius: 4).fill(C.brand)
                                .frame(width: max(0, geo.size.width * CGFloat(min(100, max(0, p))) / 100.0), height: 8)
                        }
                    }
                    .frame(height: 8)
                    .padding(.top, 14)
                } else {
                    ProgressView().tint(C.brand).padding(.top, 14)
                }
                HStack {
                    if let p = em.pct {
                        Text("\(p)%")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(C.brand)
                    }
                    Spacer()
                    Text(em.countText)
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: 0x888888))
                        .lineLimit(1)
                }
                .padding(.top, 8)
                Text(em.fileText.isEmpty ? "准备中…" : em.fileText)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: 0x999999))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 6)
                Hairline().padding(.top, 16)
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x5A6474))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { em.cancel() }
                    Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                    Text("后台")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.link)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            em.backgrounded = true
                            em.visible = false
                            AppModel.shared.showToast("已在后台继续解压，完成后会提醒你")
                        }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
    }

    private func passwordBox(_ p: ExtractManager.PWPrompt) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text("压缩包已加密，请输入密码")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(C.textMain)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 22)
                    .padding(.horizontal, 22)
                Text("\(p.archiveName)  →  \(p.outName)/")
                    .font(.system(size: 13))
                    .foregroundColor(Color(hex: 0x333333))
                    .lineLimit(2)
                    .padding(.top, 12)
                    .padding(.horizontal, 22)
                TextField(p.wrong ? "密码错误，请重新输入" : "解压密码（无密码留空）", text: $pwText)
                    .font(.system(size: 14))
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(C.chipBg)
                    .cornerRadius(8)
                    .padding(.top, 10)
                    .padding(.horizontal, 22)
                Hairline().padding(.top, 18)
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x5A6474))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            em.cancel()
                            em.dismissPassword()
                        }
                    Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                    Text("解压")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.link)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            let pw = pwText.trimmingCharacters(in: .whitespacesAndNewlines)
                            em.providePassword(pw)
                            em.dismissPassword()
                        }
                }
            }
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
        .onAppear {
            if p.wrong { pwText = "" }
        }
    }

    private func finishBox(_ f: ExtractManager.FinishInfo) -> some View {
        Group {
            if f.state == ExtractManager.STATE_DONE {
                miniAlert(
                    title: "解压完成",
                    message: "「\(f.srcName)」已解压（\(f.count) 个文件）\n是否打开到文件路径？",
                    confirm: "打开", cancel: "取消",
                    onConfirm: {
                        em.dismissFinish()
                        let m = AppModel.shared
                        m.localSearchShown = false
                        m.localSearchQuery = ""
                        m.localCur = f.outDir
                        m.switchTab(2)
                    },
                    onCancel: { em.dismissFinish() })
            } else if f.state == ExtractManager.STATE_FAILED {
                miniAlert(title: "解压失败", message: f.error.isEmpty ? "解压失败" : f.error,
                          confirm: "好", cancel: nil,
                          onConfirm: { em.dismissFinish() }, onCancel: nil)
            } else {
                EmptyView().onAppear {
                    AppModel.shared.showToast("已取消解压")
                    em.dismissFinish()
                }
            }
        }
    }
}

/// 小确认框（解压完成/失败用，结构同 AlertLayer）
struct miniAlert: View {
    let title: String
    let message: String
    let confirm: String
    let cancel: String?
    let onConfirm: () -> Void
    let onCancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(C.textMain)
                    .padding(.top, 22)
                    .padding(.horizontal, 22)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundColor(Color(hex: 0x5A6474))
                    .multilineTextAlignment(.center)
                    .padding(.top, 14)
                    .padding(.horizontal, 22)
                Hairline().padding(.top, 18)
                if let cancel = cancel {
                    HStack(spacing: 0) {
                        Text(cancel)
                            .font(.system(size: 15))
                            .foregroundColor(Color(hex: 0x5A6474))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { onCancel?() }
                        Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                        Text(confirm)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(C.link)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { onConfirm() }
                    }
                } else {
                    Text(confirm)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.link)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { onConfirm() }
                }
            }
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
    }
}

// MARK: - 上传进度弹窗层

struct UploadLayer: View {
    @ObservedObject var uc = UploadCenter.shared

    var body: some View {
        Group {
            if uc.visible {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 0) {
                        Text("上传中")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(C.textMain)
                            .padding(.top, 22)
                        Text(uc.message)
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: 0x5A6474))
                            .multilineTextAlignment(.center)
                            .padding(.top, 14)
                            .padding(.horizontal, 22)
                        Hairline().padding(.top, 18)
                        Text("取消")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(C.link)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { uc.canceled = true }
                    }
                    .frame(width: 300)
                    .background(C.bg)
                    .cornerRadius(14)
                }
            }
        }
    }
}

// MARK: - 1.2.47: 应用内更新下载进度弹窗（标题/文件名/进度条/百分比/速度/取消）

struct UpdateLayer: View {
    @ObservedObject var uc = UpdateCenter.shared

    var body: some View {
        Group {
            if uc.visible {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(alignment: .leading, spacing: 0) {
                        Text("下载更新")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(C.textMain)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 22)
                        Text(uc.fileName)
                            .font(.system(size: 12))
                            .foregroundColor(Color(hex: 0x5A6474))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.top, 10)
                        if uc.failed {
                            Text(uc.message.isEmpty ? "下载失败" : uc.message)
                                .font(.system(size: 13))
                                .foregroundColor(C.redErr)
                                .padding(.top, 12)
                        } else {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0xE3EAF0)).frame(height: 8)
                                    RoundedRectangle(cornerRadius: 4).fill(C.brand)
                                        .frame(width: max(0, geo.size.width * CGFloat(min(100, max(0, uc.pct))) / 100.0), height: 8)
                                }
                            }
                            .frame(height: 8)
                            .padding(.top, 14)
                            HStack {
                                Text("\(uc.pct)%")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(C.brand)
                                Spacer()
                                Text(uc.total > 0 ? Fmt.sizeB(uc.done) + " / " + Fmt.sizeB(uc.total) : Fmt.sizeB(uc.done))
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: 0x888888))
                            }
                            .padding(.top, 8)
                            if uc.speed > 0 {
                                Text(Fmt.sizeB(uc.speed) + "/s")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: 0x999999))
                                    .padding(.top, 4)
                            }
                        }
                        Hairline().padding(.top, 14)
                        if uc.failed {
                            Text("好")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(C.link)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture { uc.dismiss() }
                        } else {
                            Text("取消")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(C.link)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture { UpdateManager.cancelDownload() }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 6)
                    .frame(width: 300)
                    .background(C.bg)
                    .cornerRadius(14)
                }
            }
        }
    }
}

// MARK: - 分享链接浮层（1.2.21 官方风）：剪贴板分享 → 「资源分享」页（同官方客户端布局）

struct ShareLayer: View {
    @ObservedObject var M = AppModel.shared

    private var pickedCount: Int { M.sharePicked.count }
    private var allSelected: Bool {
        !M.shareFiles.isEmpty && M.shareFiles.allSatisfy { M.sharePicked[$0.fsId] != nil }
    }

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        if M.shareVisible {
            ZStack {
                C.bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    // 顶栏：‹ + 居中「资源分享」
                    ZStack {
                        Text("资源分享")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(C.textMain)
                        HStack {
                            Text("‹")
                                .font(.system(size: 28))
                                .foregroundColor(C.textMain)
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture { shareBack() }
                            Spacer()
                        }
                    }
                    .frame(height: 44)
                    // 分享者行
                    HStack(spacing: 0) {
                        ZStack {
                            Circle().fill(Color(hex: 0x2E8FFF)).frame(width: 34, height: 34)
                            Text(M.shareUserName.isEmpty ? "网" : String(M.shareUserName.prefix(1)).uppercased())
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                        }
                        Text(M.shareUserName.isEmpty ? "网盘用户" : M.shareUserName)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(C.textMain)
                            .padding(.leading, 8)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    // 信息行
                    HStack(spacing: 0) {
                        Text((pickedCount > 0 ? "已选择\(pickedCount)个文件" : "共有\(M.shareFiles.count)个文件") + "  永久有效")
                            .font(.system(size: 12))
                            .foregroundColor(C.textSub)
                        Spacer()
                        Text(allSelected ? "取消全选" : "全选")
                            .font(.system(size: 12))
                            .foregroundColor(C.link)
                            .padding(.leading, 10)
                            .contentShape(Rectangle())
                            .onTapGesture { toggleAll() }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    Hairline()
                    // 列表
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(M.shareFiles.enumerated()), id: \.offset) { _, f in
                                shareRow(f)
                            }
                            if M.shareFiles.isEmpty && !M.shareBusy {
                                Text("（空文件夹）")
                                    .font(.system(size: 13))
                                    .foregroundColor(C.textSub)
                                    .padding(.top, 30)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Hairline()
                    // 底部栏：下载 | 转存到：/来自分享 › | 保存
                    HStack(spacing: 10) {
                        VStack(spacing: 1) {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(C.textMain)
                            Text("下载")
                                .font(.system(size: 10))
                                .foregroundColor(C.textMain)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if pickedCount == 0 { M.showToast("先勾选文件"); return }
                            M.shareTransferAndDownload(alsoDownload: true)
                        }
                        Text("转存到： /来自分享 ›")
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: 0x5A6474))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(C.btnLight)
                            .clipShape(RoundedCornerShape(radius: 20, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                        Text("保存")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 118, height: 42)
                            .background(C.link)
                            .clipShape(RoundedCornerShape(radius: 21, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if pickedCount == 0 { M.showToast("先勾选文件"); return }
                                M.shareTransferAndDownload(alsoDownload: false)
                            }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
            }
            .transition(.move(edge: .bottom))
        }
    }

    private func shareBack() {
        if M.shareTitleDir.isEmpty { M.shareVisible = false; return }
        var d = M.shareTitleDir
        if let i = d.lastIndex(of: "/"), i != d.startIndex { d = String(d[..<i]) } else { d = "" }
        M.shareNavigate(d)
    }

    private func toggleAll() {
        if allSelected { M.sharePicked = [:] }
        else {
            var d: [Int64: BaiduApi.ShareFile] = [:]
            for f in M.shareFiles { d[f.fsId] = f }
            M.sharePicked = d
        }
    }

    private func shareRow(_ f: BaiduApi.ShareFile) -> some View {
        let picked = M.sharePicked[f.fsId] != nil
        return HStack(spacing: 0) {
            Icon(name: f.isDir ? "ic_ft_folder" : FileIcons.listIcon(name: f.name), size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name)
                    .font(.system(size: 14.5))
                    .foregroundColor(C.textMain)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if f.mtime > 0 {
                    Text(ShareLayer.dateFmt.string(from: Date(timeIntervalSince1970: Double(f.mtime))))
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: 0xA9B2C3))
                }
            }
            .padding(.leading, 10)
            Spacer(minLength: 0)
            ZStack {
                if picked {
                    Circle().fill(Color(hex: 0x2E8FFF)).frame(width: 22, height: 22)
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                } else {
                    Circle().stroke(Color(hex: 0xC8CDD8), lineWidth: 1.5).frame(width: 22, height: 22)
                }
            }
            .frame(width: 22, height: 22)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            if picked { M.sharePicked.removeValue(forKey: f.fsId) } else { M.sharePicked[f.fsId] = f }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            if f.isDir { M.shareNavigate(f.path) }
        }
    }
}

// MARK: - 「查看复制的分享链接」居中卡片（复刻官方客户端弹窗：圆图标+文案+立即查看）

struct SharePromptLayer: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        if M.sharePrompt {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture { M.sharePrompt = false }
                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 0) {
                        ZStack {
                            Circle().fill(Color(hex: 0xEAF3FF)).frame(width: 92, height: 92)
                            Image(systemName: "link")
                                .font(.system(size: 36, weight: .semibold))
                                .foregroundColor(Color(hex: 0x3A7BF0))
                        }
                        .padding(.top, 44)
                        Text("查看复制的分享链接")
                            .font(.system(size: 16.5))
                            .foregroundColor(C.textMain)
                            .padding(.top, 16)
                        Text("立即查看")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(C.link)
                            .clipShape(RoundedCornerShape(radius: 23, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                M.sharePrompt = false
                                M.openShare(M.sharePromptLink, M.sharePromptPwd)
                            }
                            .padding(.horizontal, 36)
                            .padding(.top, 18)
                            .padding(.bottom, 22)
                    }
                    .frame(width: 300)
                    .background(RoundedRectangle(cornerRadius: 16).fill(C.bg))
                    Text("✕")
                        .font(.system(size: 14))
                        .foregroundColor(Color(hex: 0xB0B6C3))
                        .padding(12)
                        .contentShape(Rectangle())
                        .onTapGesture { M.sharePrompt = false }
                }
            }
        }
    }
}
