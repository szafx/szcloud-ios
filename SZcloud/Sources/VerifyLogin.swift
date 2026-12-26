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

// MARK: - 短信验证码登录（官方同款流程 + 1.2.41 手机号登录）

struct SmsLoginScreen: View {
    let onBack: () -> Void

    @State private var accounts: [NativeLogin.SmsAccount] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var err = ""
    @State private var sent = false
    @State private var code = ""
    @State private var phone = ""
    @State private var sentIsPhone = false   // 已发码目标：手机号 or 最近登录账号
    @State private var sentUid = ""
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

                // 1.2.41: 手机号直接登录（官方手机号验证码流程；新设备不用先密码登录）
                if sent && sentIsPhone {
                    Text("已向 \(phone) 发送验证码")
                        .font(.system(size: 14))
                        .foregroundColor(C.textGray)
                } else {
                    TextField("手机号", text: $phone)
                        .keyboardType(.numberPad)
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 16))
                        .foregroundColor(C.textMain)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(C.sectionGray)
                        .cornerRadius(10)
                }

                Button(action: sendPhone) {
                    Text(busy ? "发送中…" : (countdown > 0 ? "重新发送（\(countdown)s）" : "获取验证码"))
                        .font(.system(size: 13))
                        .foregroundColor(countdown > 0 ? C.textHint : C.link)
                        .frame(maxWidth: .infinity)
                }
                .disabled(countdown > 0 || busy)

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

                if sent {
                    Button(action: submit) {
                        Text(busy ? "登录中…" : "登录")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(code.count < 4 || busy ? C.fab.opacity(0.4) : C.fab)
                            .cornerRadius(24)
                    }
                    .disabled(code.count < 4 || busy)
                }

                // 最近登录账号（有种子 BDUSS 时）：点一下直接给该账号发码（老路径，1.2.35）
                if !accounts.isEmpty {
                    Text("最近登录账号")
                        .font(.system(size: 12))
                        .foregroundColor(C.textHint)
                        .padding(.top, 4)
                    ForEach(accounts) { acc in
                        HStack {
                            Text("账号：\(acc.displayName)")
                                .font(.system(size: 14))
                                .foregroundColor(C.textMain)
                            Spacer()
                            Text(sent && !sentIsPhone && sentUid == acc.uid ? "已发送" : "发验证码")
                                .font(.system(size: 13))
                                .foregroundColor(C.link)
                        }
                        .frame(height: 42)
                        .contentShape(Rectangle())
                        .onTapGesture { sendAcc(acc) }
                    }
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
        guard !loaded else { return }
        loaded = true
        // 1.2.41: 没种子 BDUSS 也能手机号登录 → historylist 只在有种子时拉「最近登录账号」快捷项
        let seed = Prefs.smsSeedBduss
        guard !seed.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let acc = (try? NativeLogin.smsHistory(seedBduss: seed)) ?? []
            DispatchQueue.main.async {
                accounts = acc
            }
        }
    }

    private func sendPhone() {
        guard countdown == 0, !busy else { return }
        let p = phone.trimmingCharacters(in: .whitespaces)
        guard p.count == 11, p.allSatisfy({ $0.isNumber }) else {
            err = "请输入 11 位手机号"
            return
        }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeLogin.smsSendPhone(p)
                DispatchQueue.main.async {
                    busy = false
                    sent = true
                    sentIsPhone = true
                    sentUid = ""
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

    private func sendAcc(_ acc: NativeLogin.SmsAccount) {
        guard countdown == 0, !busy else { return }
        busy = true
        err = ""
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeLogin.smsSend(uid: acc.uid)
                DispatchQueue.main.async {
                    busy = false
                    sent = true
                    sentIsPhone = false
                    sentUid = acc.uid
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
        let isPhone = sentIsPhone
        let uid = sentUid
        let ph = phone
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let ck = isPhone ? try NativeLogin.smsLoginPhone(ph, code: c)
                                 : try NativeLogin.smsLogin(uid: uid, code: c)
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
