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
            .background(Color.white.ignoresSafeArea())

            ToastLayer()
            AlertLayer()
            SheetLayer()
            ExtractLayer()
            UploadLayer()
            ShareLayer()
            SharePromptLayer()
        }
        .fullScreenCover(item: $M.playerRoute) { r in
            PlayerScreen(spec: r.spec)
        }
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
            Hairline()
            HStack(spacing: 0) {
                item(0, "ic_nav_files", "网盘")
                item(1, "ic_v_transfer", "传输")
                item(2, "ic_nav_local", "本地")
                item(3, "ic_nav_mine", "我的")
            }
            .frame(height: 52)
        }
        .background(Color.white)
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
                        if let cancel = a.cancel {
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
                    .background(Color.white)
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
                                    .fill(Color.white)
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
            .background(Color.white)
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
            .background(Color.white)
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
            .background(Color.white)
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
                    .background(Color.white)
                    .cornerRadius(14)
                }
            }
        }
    }
}

// MARK: - 分享链接浮层（1.2.21：剪贴板分享 → 列表 → 勾选 → 转存到 /来自分享 并下载）

struct ShareLayer: View {
    @ObservedObject var M = AppModel.shared

    private var pickedCount: Int { M.sharePicked.count }

    var body: some View {
        if M.shareVisible {
            ZStack {
                Color.white.ignoresSafeArea()
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Text(M.shareTitleDir.isEmpty ? "✕" : "‹ 返回")
                            .font(.system(size: 15))
                            .foregroundColor(C.link)
                            .padding(8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if M.shareTitleDir.isEmpty { M.shareVisible = false; return }
                                var d = M.shareTitleDir
                                if let i = d.lastIndex(of: "/"), i != d.startIndex {
                                    d = String(d[..<i])
                                } else { d = "" }
                                M.shareNavigate(d)
                            }
                        Text(M.shareTitleDir.isEmpty ? "分享文件" : "分享文件 · " + (M.shareTitleDir as NSString).lastPathComponent)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(C.textMain)
                            .lineLimit(1)
                            .padding(.leading, 4)
                        Spacer(minLength: 0)
                        if M.shareBusy { ProgressView().scaleEffect(0.8) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    Hairline()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(M.shareFiles.enumerated()), id: \.offset) { _, f in
                                shareRow(f)
                                Hairline().padding(.leading, 40)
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
                    Text(pickedCount == 0 ? "勾选文件后保存到网盘" : "保存到网盘（\(pickedCount) 项）")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(pickedCount == 0 ? C.textSub : .white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(pickedCount == 0 ? C.btnLight : C.link)
                        .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                        .contentShape(Rectangle())
                        .onTapGesture { if pickedCount > 0 && !M.shareBusy { M.shareTransferAndDownload() } }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                }
            }
            .transition(.move(edge: .bottom))
        }
    }

    private func shareRow(_ f: BaiduApi.ShareFile) -> some View {
        let picked = M.sharePicked[f.fsId] != nil
        return HStack(spacing: 0) {
            if f.isDir {
                Text("📁").font(.system(size: 17)).frame(width: 30)
            } else {
                Image(systemName: picked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 17))
                    .foregroundColor(picked ? C.link : C.textSub)
                    .frame(width: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name)
                    .font(.system(size: 14))
                    .foregroundColor(C.textMain)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !f.isDir {
                    Text(Fmt.sizeB(f.size))
                        .font(.system(size: 11))
                        .foregroundColor(C.textSub)
                }
            }
            Spacer(minLength: 0)
            if f.isDir {
                Text("›").font(.system(size: 18)).foregroundColor(C.textLight)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            if f.isDir {
                M.shareNavigate(f.path)
            } else {
                if M.sharePicked[f.fsId] != nil { M.sharePicked.removeValue(forKey: f.fsId) }
                else { M.sharePicked[f.fsId] = f }
            }
        }
    }
}

// MARK: - 「检测到分享链接」底部卡片弹层（1.2.21：同 App 其他弹层风格）

struct SharePromptLayer: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        if M.sharePrompt {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { M.sharePrompt = false }
                VStack(spacing: 0) {
                    SheetChrome(title: "检测到分享链接", onClose: { M.sharePrompt = false }) {
                        VStack(spacing: 0) {
                            Text("pan.baidu.com/s/" + M.sharePromptLink)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(C.link)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18)
                                .padding(.top, 4)
                            if !M.sharePromptPwd.isEmpty {
                                Text("提取码 " + M.sharePromptPwd + " · 已自动填入")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: 0x5A6474))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color(hex: 0xF1F3F8))
                                    .cornerRadius(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 18)
                                    .padding(.top, 8)
                            }
                            Text("· 打开分享可查看文件列表（可进子目录）\n· 勾选文件可保存到网盘「/来自分享」")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(hex: 0x8A94A6))
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18)
                                .padding(.top, 10)
                            HStack(spacing: 12) {
                                LightButton(title: "取消") { M.sharePrompt = false }
                                PrimaryButton(title: "打开分享") {
                                    M.sharePrompt = false
                                    M.openShare(M.sharePromptLink, M.sharePromptPwd)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                            .padding(.bottom, 18)
                        }
                    }
                }
                .background(
                    RoundedCornerShape(radius: 16, corners: [.topLeft, .topRight])
                        .fill(Color.white)
                        .ignoresSafeArea(edges: .bottom)
                )
            }
            .transition(.move(edge: .bottom))
        }
    }
}
