import SwiftUI
import WebKit

/// 1.2.33: SAPI native 登录 400023（换设备/换账号 → 强制安全验证）的 authwidget 网页验证。
/// 流程：NativeLogin.login 抛 VerifyRequest（gotoUrl + 登录会话 cookie）→ 本页 WKWebView
/// 带 cookie 打开 wappass `/v6/authwidget?...scene=login_force_verify` → 用户选手机号验证收短信、输码 →
/// 验证成功页面跳 waploginsucc 并向 webview 下发 BDUSS cookie → 轮询 cookieStore 拿到后
/// 组装 app 风格 cookie（BDUSS/PTOKEN/BAIDU_TPL/cuid/tcuid）完成登录。
///
/// ⚠ 必须带「同一次登录会话的 cookie」打开 authwidget（cuid + BAIDUID + BAIDUID_BFESS + logTraceID）——
/// 不带 → POST /v3/api/auth/widget 返回 110001「参数错误」（页面显示「系统繁忙」）。
/// Playwright 实测：带上后 → 验证方式列表（mobile/bankcard/mobileCarrier/onekey）→ 短信验证通过 → BDUSS ✓。
struct VerifyWebViewScreen: View {
    let req: NativeLogin.VerifyRequest
    let onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            VerifyWebView(req: req, onSuccess: { ck in
                Prefs.nativeLogin = true   // 验证后拿到的 BDUSS 是 app 会话（需要 iPhone UA）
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
                        .onTapGesture { onCancel() }
                        .padding(.leading, 12)
                    Spacer()
                }
                Spacer()
            }
            .padding(.top, 6)
        }
    }
}

struct VerifyWebView: UIViewRepresentable {
    let req: NativeLogin.VerifyRequest
    let onSuccess: (String) -> Void

    func makeCoordinator() -> Coord { Coord(req: req, onSuccess: onSuccess) }

    func makeUIView(context: Context) -> WKWebView {
        let store = WKWebsiteDataStore.nonPersistent()   // 专用内存 store：不污染正常登录的 cookie
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        let web = WKWebView(frame: .zero, configuration: cfg)
        context.coordinator.attach(web: web, store: store)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coord: NSObject {
        let req: NativeLogin.VerifyRequest
        let onSuccess: (String) -> Void
        weak var web: WKWebView?
        var store: WKWebsiteDataStore?
        var timer: Timer?
        var done = false

        init(req: NativeLogin.VerifyRequest, onSuccess: @escaping (String) -> Void) {
            self.req = req
            self.onSuccess = onSuccess
        }

        func attach(web: WKWebView, store: WKWebsiteDataStore) {
            self.web = web
            self.store = store
            // 1) 注入登录会话 cookie（cuid / BAIDUID / BAIDUID_BFESS / logTraceID）→ 2) 载入 gotoUrl → 3) 轮询
            let group = DispatchGroup()
            for (name, value) in req.cookies where !value.isEmpty {
                let domain = name.hasPrefix("BAIDUID") ? ".baidu.com" : ".wappass.baidu.com"
                guard let c = HTTPCookie(properties: [
                    .name: name,
                    .value: value,
                    .path: "/",
                    .domain: domain,
                    .expires: Date(timeIntervalSinceNow: 3600),
                ]) else { continue }
                group.enter()
                store.httpCookieStore.setCookie(c) { group.leave() }
            }
            group.notify(queue: .main) { [weak self] in
                guard let self = self, let u = URL(string: self.req.gotoUrl) else { return }
                self.web?.load(URLRequest(url: u))
                self.startPolling()
            }
        }

        private func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
                self?.poll()
            }
        }

        /// 验证成功后 waploginsucc 会向 webview 下发 BDUSS → 组装 app 风格 cookie → completeLogin
        private func poll() {
            guard let store = store, !done else { return }
            store.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !self.done else { return }
                var bduss = "", ptoken = "", cuid = ""
                for c in cookies where c.domain.contains("baidu.com") {
                    switch c.name {
                    case "BDUSS": if !c.value.isEmpty { bduss = c.value }
                    case "PTOKEN": if ptoken.isEmpty { ptoken = c.value }
                    case "cuid": if !c.value.isEmpty { cuid = c.value }
                    default: break
                    }
                }
                guard !bduss.isEmpty else { return }
                var parts = ["BDUSS=\(bduss)"]
                if !ptoken.isEmpty { parts.append("PTOKEN=\(ptoken)") }
                parts.append("BAIDU_TPL=netdisk")
                parts.append("cuid=\(cuid.isEmpty ? NativeLogin.SAPICUID : cuid)")
                parts.append("tcuid=\(NativeLogin.TCUID)")
                let ck = parts.joined(separator: "; ")
                DispatchQueue.main.async {
                    guard !self.done else { return }
                    self.done = true
                    self.timer?.invalidate()
                    self.timer = nil
                    self.onSuccess(ck)
                }
            }
        }
    }
}
