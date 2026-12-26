import SwiftUI

/// 1.2.35: 「短信验证码」两个原生界面（替换 1.2.33/1.2.34 的 WKWebView authwidget；全部走 HTTP 接口）：
///  - SmsVerifyScreen：400023 安全验证（authwidget 三个接口：get → send → check → loginProxy 的 xml）。
///  - SmsLoginScreen：短信验证码登录（historylist → check → /wp/api/login/sms → /wp/api/login?smsvc）。

// MARK: - 400023 安全验证（原生）

struct SmsVerifyScreen: View {
    let req: NativeLogin.VerifyRequest
    let onCancel: () -> Void
    let onSuccess: (String) -> Void

    @State private var masked = ""
    @State private var sent = false
    @State private var code = ""
    @State private var busy = false
    @State private var err = ""
    @State private var countdown = 0
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            C.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("✕")
                        .font(.system(size: 18))
                        .foregroundColor(C.textMain)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { onCancel() }
                    Spacer()
                }
                .padding(.top, 6)

                Spacer()

                Text("身份验证")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(C.textMain)
                Text(masked.isEmpty ? "为了确认您的身份，需验证手机号" : "验证码已发送至你的手机 \(masked)")
                    .font(.system(size: 14))
                    .foregroundColor(C.textGray)

                TextField("请输入短信验证码", text: $code)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 16))
                    .foregroundColor(C.textMain)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(C.sectionGray)
                    .cornerRadius(10)

                if !err.isEmpty {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundColor(C.redErr)
                }

                Button(action: submit) {
                    Text(busy ? "验证中…" : "验证")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(code.count < 4 || busy ? C.fab.opacity(0.4) : C.fab)
                        .cornerRadius(24)
                }
                .disabled(code.count < 4 || busy)

                Button(action: resend) {
                    Text(countdown > 0 ? "重新发送（\(countdown)s）" : "重新发送验证码")
                        .font(.system(size: 13))
                        .foregroundColor(countdown > 0 ? C.textHint : C.link)
                        .frame(maxWidth: .infinity)
                }
                .disabled(countdown > 0 || busy)

                Spacer()
                Spacer()
            }
            .padding(.horizontal, 24)
        }
        .onAppear(perform: start)
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }

    /// 进页面即：get（拿打码手机号）→ send（发短信）
    private func start() {
        guard !busy, !sent else { return }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let m = try NativeLogin.verifyGet(req)
                try NativeLogin.verifySend(req)
                DispatchQueue.main.async {
                    masked = m
                    sent = true
                    busy = false
                    beginCountdown()
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func resend() {
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeLogin.verifySend(req)
                DispatchQueue.main.async {
                    busy = false
                    sent = true
                    beginCountdown()
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func submit() {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard c.count >= 4 else { err = "请输入短信验证码"; return }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let ck = try NativeLogin.verifyCheck(req, code: c)
                DispatchQueue.main.async {
                    busy = false
                    onSuccess(ck)
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func beginCountdown() {
        countdown = 60
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            if countdown <= 1 {
                countdown = 0
                t.invalidate()
            } else {
                countdown -= 1
            }
        }
    }
}

// MARK: - 短信验证码登录（官方同款流程）

struct SmsLoginScreen: View {
    let onBack: () -> Void

    @State private var accounts: [NativeLogin.SmsAccount] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var err = ""
    @State private var sent = false
    @State private var code = ""
    @State private var countdown = 0
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            C.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("‹ 返回")
                        .font(.system(size: 15))
                        .foregroundColor(C.link)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { onBack() }
                    Spacer()
                    Text("✕")
                        .font(.system(size: 18))
                        .foregroundColor(C.textMain)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { AppModel.shared.showLogin = false }
                }
                .padding(.top, 6)

                Spacer()

                Text("短信验证码登录")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(C.textMain)

                if !loaded {
                    Text("加载最近登录账号…")
                        .font(.system(size: 14))
                        .foregroundColor(C.textGray)
                } else if let acc = accounts.first {
                    Text("账号：\(acc.displayName)")
                        .font(.system(size: 14))
                        .foregroundColor(C.textGray)

                    if sent {
                        TextField("短信验证码", text: $code)
                            .keyboardType(.numberPad)
                            .textInputAutocapitalization(.never)
                            .font(.system(size: 16))
                            .foregroundColor(C.textMain)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .background(C.sectionGray)
                            .cornerRadius(10)
                    }

                    if !err.isEmpty {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundColor(C.redErr)
                    }

                    Button(action: { submit(acc) }) {
                        Text(busy ? "登录中…" : "登录")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(code.count < 4 || busy ? C.fab.opacity(0.4) : C.fab)
                            .cornerRadius(24)
                    }
                    .disabled(code.count < 4 || busy)

                    Button(action: { resend(acc) }) {
                        Text(countdown > 0 ? "重新发送（\(countdown)s）" : (sent ? "重新发送验证码" : "发送验证码"))
                            .font(.system(size: 13))
                            .foregroundColor(countdown > 0 ? C.textHint : C.link)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(countdown > 0 || busy)
                } else {
                    Text("没有可用的最近登录账号，请用账号密码登录")
                        .font(.system(size: 14))
                        .foregroundColor(C.textGray)
                }

                Spacer()
                Spacer()
            }
            .padding(.horizontal, 24)
        }
        .onAppear(perform: load)
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }

    private func load() {
        guard !loaded, !busy else { return }
        busy = true
        let seed = Prefs.smsSeedBduss
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let acc = try NativeLogin.smsHistory(seedBduss: seed)
                DispatchQueue.main.async {
                    accounts = acc
                    loaded = true
                    busy = false
                    if acc.isEmpty { err = "没有可用的最近登录账号，请用账号密码登录" }
                }
            } catch {
                DispatchQueue.main.async {
                    loaded = true
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func resend(_ acc: NativeLogin.SmsAccount) {
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeLogin.smsSend(uid: acc.uid)
                DispatchQueue.main.async {
                    busy = false
                    sent = true
                    beginCountdown()
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func submit(_ acc: NativeLogin.SmsAccount) {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard c.count >= 4 else { err = "请输入短信验证码"; return }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let ck = try NativeLogin.smsLogin(uid: acc.uid, code: c)
                DispatchQueue.main.async {
                    busy = false
                    completeLogin(cookie: ck)
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    err = error.localizedDescription
                }
            }
        }
    }

    private func beginCountdown() {
        countdown = 60
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            if countdown <= 1 {
                countdown = 0
                t.invalidate()
            } else {
                countdown -= 1
            }
        }
    }
}
