import SwiftUI
import WebKit

/// 登录页（LoginActivity 移植）：WKWebView 加载 pan.baidu.com；先清掉旧 cookie（切换账号），
/// 轮询 cookie 找 BDUSS → 访问 /disk/main 让服务端下发 STOKEN → 拿齐后保存 cookie。
struct LoginScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            LoginWebView(onSuccess: { ck in finishLogin(ck) })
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
                }
                Spacer()
            }
            .padding(.top, 6)
        }
    }

    private func finishLogin(_ ck: String) {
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
