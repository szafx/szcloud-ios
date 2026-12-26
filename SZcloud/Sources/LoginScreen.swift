import SwiftUI

/// 登录入口（1.2.35）：全原生 —— 账号密码登录（SAPI native，见 NativeLogin.swift）+ 短信验证码登录。
/// 1.2.35 起去掉 WebView 网页登录；400023 安全验证也改纯 HTTP 的原生短信验证页（SmsVerifyScreen）。
struct LoginScreen: View {
    var body: some View {
        NativeLoginScreen()
    }
}

/// 登录完成的统一收尾：存 cookie、刷「我的」、重新加载列表。
func completeLogin(cookie ck: String) {
    BaiduApi.cookie = ck
    Prefs.cookie = ck
    // 1.2.35: 存「种子 BDUSS」供短信验证码登录（historylist 的 naHistoryBdussList）用
    if let r = ck.range(of: "BDUSS=") {
        let rest = ck[r.upperBound...]
        let bd = String(rest.prefix(while: { $0 != ";" }))
        if !bd.isEmpty { Prefs.smsSeedBduss = bd }
    }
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
    @State private var account = ""
    @State private var password = ""
    @State private var busy = false
    @State private var err = ""
    @State private var verify: NativeLogin.VerifyRequest?   // 400023 → 原生短信安全验证
    @State private var smsLogin = false                     // 1.2.35: 短信验证码登录子页

    var body: some View {
        ZStack {
            if smsLogin {
                SmsLoginScreen(onBack: { smsLogin = false })
            } else {
                passwordForm
            }
        }
        .fullScreenCover(item: $verify) { v in
            SmsVerifyScreen(req: v, onCancel: { verify = nil }, onSuccess: { ck in
                // 先关 verify 的 cover（verify=nil），等它退场后再 completeLogin(showLogin=false)。
                // （1.2.33 直接 completeLogin → 嵌套 fullScreenCover 关闭撞车 → 卡在登录表单）
                Prefs.nativeLogin = true
                verify = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    completeLogin(cookie: ck)
                }
            })
        }
    }

    private var passwordForm: some View {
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

                    // 1.2.35: 短信验证码登录入口（有种子 BDUSS 才有 —— historylist 需要它换 uid）
                    if !Prefs.smsSeedBduss.isEmpty {
                        Button(action: { smsLogin = true }) {
                            Text("短信验证码登录")
                                .font(.system(size: 13))
                                .foregroundColor(C.link)
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.top, 2)
                    } else {
                        Text("短信验证码登录：首次使用请先用账号密码登录一次")
                            .font(.system(size: 11))
                            .foregroundColor(C.textHint)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 2)
                    }

                    Text("提示：登录方式与官方 App 同源（SAPI），登录后下载权限与 App 一致。")
                        .font(.system(size: 11))
                        .foregroundColor(C.textHint)
                }
                .padding(.horizontal, 24)

                Spacer()
                Spacer()
            }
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
                // 400023（换设备/换账号）→ 原生短信安全验证（SmsVerifyScreen）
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
