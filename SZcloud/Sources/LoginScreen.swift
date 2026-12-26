import SwiftUI
import WebKit

/// 登录入口（1.2.29）：默认「账号密码登录」= SAPI native 登录（见 NativeLogin.swift）；
/// 可切到「网页登录」= 原 WKWebView 方案。
struct LoginScreen: View {
    @State private var webMode = false

    var body: some View {
        Group {
            if webMode {
                LoginWebViewScreen(switchToNative: { webMode = false })
            } else {
                NativeLoginScreen(switchToWeb: { webMode = true })
            }
        }
    }
}

/// 登录完成的统一收尾（web / native 共用）：存 cookie、刷「我的」、重新加载列表。
func completeLogin(cookie ck: String) {
    BaiduApi.cookie = ck
    Prefs.cookie = ck
    let m = AppModel.shared
    m.clearMineCache()
    m.loggedIn = true
    m.showToast("登录成功")
    m.checkAccountAsync(false)
    m.refreshMine()
    m.loadDir(m.currentPath)
    m.showLogin = false
}

// MARK: - 账号密码登录（SAPI native 登录，1.2.29）

struct NativeLoginScreen: View {
    let switchToWeb: () -> Void

    @State private var account = ""
    @State private var password = ""
    @State private var busy = false
    @State private var err = ""
    @State private var verify: NativeLogin.VerifyRequest?   // 1.2.33: 400023 → 安全验证 WebView

    var body: some View {
        ZStack {
            C.bg.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    Text("✕")
                        .font(.system(size: 18))
                        .foregroundColor(C.textMain)
                        .frame(width: 44, height: 44)
                        .background(C.chipBg)
                        .clipShape(Circle())
                        .contentShape(Circle())
                        .onTapGesture { AppModel.shared.showLogin = false }
                }
                .padding(.top, 6)
                .padding(.trailing, 12)

                Spacer()

                VStack(alignment: .leading, spacing: 14) {
                    Text("登录百度网盘")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(C.textMain)
                    Text("账号密码登录")
                        .font(.system(size: 13))
                        .foregroundColor(C.textGray)

                    VStack(spacing: 0) {
                        TextField("手机号 / 用户名 / 邮箱", text: $account)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .font(.system(size: 15))
                            .foregroundColor(C.textMain)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                        Hairline()
                        SecureField("密码", text: $password)
                            .font(.system(size: 15))
                            .foregroundColor(C.textMain)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                    }
                    .background(C.sectionGray)
                    .cornerRadius(10)

                    if !err.isEmpty {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundColor(C.redErr)
                    }

                    Button(action: doLogin) {
                        Text(busy ? "登录中…" : "登录")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(account.isEmpty || password.isEmpty || busy ? C.fab.opacity(0.4) : C.fab)
                            .cornerRadius(24)
                    }
                    .disabled(account.isEmpty || password.isEmpty || busy)

                    Button(action: switchToWeb) {
                        Text("使用网页登录（WebView）")
                            .font(.system(size: 13))
                            .foregroundColor(C.link)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 2)

                    Text("提示：账号密码登录与官方 App 同源（SAPI），登录后下载权限与 App 一致。")
                        .font(.system(size: 11))
                        .foregroundColor(C.textHint)
                }
                .padding(.horizontal, 24)

                Spacer()
                Spacer()
            }
        }
        .fullScreenCover(item: $verify) { v in
            VerifyWebViewScreen(req: v, onCancel: { verify = nil }, onSuccess: { ck in
                // 1.2.34: 先关 verify 的 cover（verify=nil），等它退场后再 completeLogin(showLogin=false)。
                // 1.2.33 直接在 onSuccess 里 completeLogin → 嵌套 fullScreenCover 关闭撞车 → 卡在登录表单。
                Prefs.nativeLogin = true
                verify = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    completeLogin(cookie: ck)
                }
            })
        }
    }

    private func doLogin() {
        let acc = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = password
        guard !acc.isEmpty, !pwd.isEmpty else { err = "请输入账号和密码"; return }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let ck = try NativeLogin.login(account: acc, password: pwd)
                DispatchQueue.main.async {
                    busy = false
                    completeLogin(cookie: ck)
                }
            } catch let vr as NativeLogin.VerifyRequest {
                // 1.2.33: 400023（换设备/换账号）→ 弹 WebView 走短信安全验证
                DispatchQueue.main.async {
                    busy = false
                    verify = vr
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 网页登录（原 WKWebView 方案）

/// 登录页（LoginActivity 移植）：WKWebView 加载 pan.baidu.com；先清掉旧 cookie（切换账号），
/// 轮询 cookie 找 BDUSS → 访问 /disk/main 让服务端下发 STOKEN → 拿齐后保存 cookie。
struct LoginWebViewScreen: View {
    let switchToNative: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            LoginWebView(onSuccess: { ck in
                Prefs.nativeLogin = false   // 网页会话 → 继续用桌面 UA
                completeLogin(cookie: ck)
            })
            .ignoresSafeArea()
            VStack {
                HStack {
                    Text("✕")
                        .font(.system(size: 18))
                        .foregroundColor(C.textMain)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.92))
                        .clipShape(Circle())
                        .contentShape(Circle())
                        .onTapGesture { AppModel.shared.showLogin = false }
                        .padding(.leading, 12)
                    Spacer()
                    Button(action: switchToNative) {
                        Text("账号密码登录")
                            .font(.system(size: 13))
                            .foregroundColor(C.link)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.92))
                            .clipShape(Capsule())
                    }
                    .padding(.trailing, 12)
                }
                Spacer()
            }
            .padding(.top, 6)
        }
    }
}

struct LoginWebView: UIViewRepresentable {
    let onSuccess: (String) -> Void

    func makeCoordinator() -> Coord {
        Coord(onSuccess: onSuccess)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: cfg)
        context.coordinator.web = web
        // 切换账号：先清掉 WebView 里旧账号的 cookie 再加载登录页 ——
        // 否则一打开就是旧账号已登录态，会立刻判「登录成功」秒退，根本没机会换号
        WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast) {
            DispatchQueue.main.async {
                web.load(URLRequest(url: URL(string: "https://pan.baidu.com/")!))
            }
        }
        context.coordinator.startPolling()
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coord: NSObject {
        let onSuccess: (String) -> Void
        weak var web: WKWebView?
        var timer: Timer?
        var visitedMain = false
        var done = false

        init(onSuccess: @escaping (String) -> Void) {
            self.onSuccess = onSuccess
        }

        func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
                self?.poll()
            }
        }

        private func poll() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !self.done else { return }
                var parts: [String] = []
                var hasB = false
                var hasS = false
                for c in cookies where c.domain.contains("baidu.com") {
                    parts.append("\(c.name)=\(c.value)")
                    if c.name == "BDUSS" && !c.value.isEmpty { hasB = true }
                    if c.name == "STOKEN" && !c.value.isEmpty { hasS = true }
                }
                guard hasB else { return }
                let ck = parts.joined(separator: "; ")
                DispatchQueue.main.async {
                    if !self.visitedMain {
                        // 登录成功后访问一次网盘首页，让服务端下发 STOKEN
                        self.visitedMain = true
                        self.web?.load(URLRequest(url: URL(string: "https://pan.baidu.com/disk/main")!))
                    }
                    if hasS && !self.done {
                        self.done = true
                        self.timer?.invalidate()
                        self.timer = nil
                        self.onSuccess(ck)
                    }
                }
            }
        }
    }
}
