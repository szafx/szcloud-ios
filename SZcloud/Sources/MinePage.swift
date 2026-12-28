import SwiftUI

/// 我的页（复刻安卓 pageMine：头像/空间卡/资产卡/领取加速券/账号状态/设置/检查更新/关于/退出登录）
struct MinePage: View {
    @ObservedObject var M = AppModel.shared
    @ObservedObject var T = XunleiTrialModel.shared   // 1.2.46: 迅雷试用
    @ObservedObject var XM = XunleiModel.shared        // 1.2.47: 迅雷昵称/头像
    @ObservedObject var tick = Ticker.shared
    @State private var assetsExpanded = false   // 1.2.21: 我的资产默认折叠
    @State private var xlLogin = false           // 1.2.46: 迅雷登录页

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                let _ = tick.n   // 0.5s 刷新（迅雷试用倒计时）
                Text("我的")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(C.textMain)
                    .padding(.leading, 16)
                    .padding(.top, 12)

                if M.provider == "xunlei" {
                    xunleiSection
                } else {
                    baiduSection
                }
                Color.clear.frame(height: 30)
            }
        }
        .background(C.bg)
        .fullScreenCover(isPresented: $xlLogin) { XunleiLoginView() }
        .onAppear {
            if M.provider == "xunlei" { XM.loadProfileIfStale() }
        }
    }

    @ViewBuilder private var baiduSection: some View {
                // 头像 + 用户名 + 登录/切换账号
                HStack(spacing: 0) {
                    ZStack {
                        Circle().fill(Color(hex: 0xEEF3FB))
                        if let p = M.mineUserPhoto, !p.isEmpty, let u = URL(string: p) {
                            AsyncImage(url: u) { phase in
                                if let img = phase.image {
                                    img.resizable().scaledToFill()
                                } else {
                                    Icon(name: "ic_nav_mine", size: 30)
                                }
                            }
                        } else {
                            Icon(name: "ic_nav_mine", size: 30)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(C.textMain)
                        Text(M.loggedIn ? "百度网盘账号" : "登录后即可浏览网盘与下载")
                            .font(.system(size: 11))
                            .foregroundColor(C.textSub)
                    }
                    .padding(.leading, 14)
                    Spacer(minLength: 0)
                    Text(M.loggedIn ? "切换账号" : "登录")
                        .font(.system(size: 13))
                        .foregroundColor(C.link)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(C.btnLight)
                        .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                        .contentShape(Rectangle())
                        .onTapGesture { M.showLogin = true }
                }
                .padding(18)

                if M.loggedIn { spaceCard }
                if M.loggedIn { assetsBox }

                Rectangle().fill(C.sectionGray).frame(height: 6)

                couponRow

                Hairline().padding(.leading, 50)
                trialRow

                Hairline().padding(.leading, 50)
                riskRow
                Hairline().padding(.leading, 50)
                settingsRow
                Hairline().padding(.leading, 50)
                updateRow
                Hairline().padding(.leading, 50)
                aboutRow
                if M.loggedIn { logoutRow }
    }

    // MARK: - 迅雷 flavor 的「我的」（1.2.46: 切到迅雷网盘时只显示迅雷账号的内容，不混百度信息）

    @ViewBuilder private var xunleiSection: some View {
        HStack(spacing: 0) {
            ZStack {
                Circle().fill(Color(hex: 0xEEF3FB))
                // 1.2.47: 迅雷头像（/logininfo/compose 的 avatar；无自定义头像时回落占位图标）
                if XunleiApi.isLoggedIn, !XM.avatar.isEmpty, let u = URL(string: XM.avatar) {
                    AsyncImage(url: u) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            Icon(name: "ic_nav_mine", size: 30)
                        }
                    }
                } else {
                    Icon(name: "ic_nav_mine", size: 30)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(xunleiDisplayName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(C.textMain)
                Text(XunleiApi.isLoggedIn ? "迅雷云盘账号" : "登录后即可浏览迅雷云盘与下载")
                    .font(.system(size: 11))
                    .foregroundColor(C.textSub)
            }
            .padding(.leading, 14)
            Spacer(minLength: 0)
            Text(XunleiApi.isLoggedIn ? "切换账号" : "登录")
                .font(.system(size: 13))
                .foregroundColor(C.link)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(C.btnLight)
                .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                .contentShape(Rectangle())
                .onTapGesture { xlLogin = true }
        }
        .padding(18)

        if XunleiApi.isLoggedIn {
            xunleiRow
            Hairline().padding(.leading, 50)
            xunleiTrialRow
        }

        Rectangle().fill(C.sectionGray).frame(height: 6)

        updateRow
        Hairline().padding(.leading, 50)
        aboutRow
        if XunleiApi.isLoggedIn { xunleiLogoutRow }
    }

    private var xunleiDisplayName: String {
        if !XunleiApi.isLoggedIn { return "未登录" }
        if !XM.nickname.isEmpty { return XM.nickname }   // 1.2.47: 迅雷昵称（180****8621 之类）
        if !XunleiApi.userId.isEmpty { return "迅雷用户 …" + String(XunleiApi.userId.suffix(6)) }
        return "已登录"
    }

    private var xunleiTrialRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_transfer", size: 20, tint: Color(hex: 0xFF9800))
            Text("迅雷试用（每日 4 次）")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text(T.statusText)
                .font(.system(size: 13))
                .foregroundColor(T.remaining > 0 || T.windowActive ? C.teal : (T.cooldownUntil != nil ? C.orange : C.textSub))
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture {
            T.refresh()
            M.sheet = .xlTrial
        }
    }

    private var xunleiLogoutRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_op_delete", size: 20, tint: C.redErr)
            Text("退出登录（迅雷云盘）")
                .font(.system(size: 15))
                .foregroundColor(C.redErr)
                .padding(.leading, 12)
            Spacer()
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture {
            M.alert = AlertKind(title: "退出迅雷云盘登录？", message: nil, confirm: "退出", cancel: "取消", onConfirm: {
                XunleiApi.logout()
                let xm = XunleiModel.shared
                xm.loggedIn = false
                xm.files = []
                xm.stack = [XlCrumb(id: "", name: "迅雷云盘")]
                xm.nickname = ""
                xm.avatar = ""
                XunleiTrialModel.shared.android = nil
                XunleiTrialModel.shared.ios = nil
                M.showToast("已退出迅雷云盘")
            })
        }
    }

    private var displayName: String {
        if !M.loggedIn { return "未登录" }
        if let u = M.mineUser, !u.isEmpty { return u }
        return "已登录"
    }

    // MARK: - 迅雷云盘配额（1.2.44）

    @State private var xlQuota: [Int64] = []

    private var xunleiRow: some View {
        HStack(spacing: 0) {
            Text("迅雷云盘")
                .font(.system(size: 13))
                .foregroundColor(C.textMid)
            Spacer()
            if xlQuota.count >= 2, xlQuota[1] > 0 {
                Text("已用 " + Fmt.sizeB(xlQuota[0]) + " / 共 " + Fmt.sizeB(xlQuota[1]))
                    .font(.system(size: 12))
                    .foregroundColor(C.textSub)
            } else {
                Text("点此加载配额")
                    .font(.system(size: 12))
                    .foregroundColor(C.link)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 36)
        .contentShape(Rectangle())
        .onTapGesture { loadXlQuota() }
        .onAppear { if xlQuota.isEmpty { loadXlQuota() } }
    }

    private func loadXlQuota() {
        DispatchQueue.global().async {
            if let q = try? XunleiApi.aboutQuota() {
                DispatchQueue.main.async { xlQuota = [q.used, q.total] }
            }
        }
    }

    // MARK: - 网盘空间卡

    private var spaceCard: some View {
        Group {
            if let q = M.mineQuota, q.count >= 2, q[1] > 0 {
                let used = q[0]
                let total = q[1]
                let pct = Int(min(100, used * 100 / total))
                VStack(spacing: 0) {
                    HStack {
                        Text("网盘空间")
                            .font(.system(size: 13))
                            .foregroundColor(C.textMid)
                        Spacer()
                        Text("已用 \(pct)%")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(C.link)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2).fill(C.progressTrack).frame(height: 4)
                            RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x2E8FFF))
                                .frame(width: max(0, geo.size.width * CGFloat(min(1000, used * 1000 / total)) / 1000.0), height: 4)
                        }
                    }
                    .frame(height: 4)
                    .padding(.top, 8)
                    HStack {
                        Text("已用 " + Fmt.sizeB(used) + " / 共 " + Fmt.sizeB(total))
                            .font(.system(size: 12))
                            .foregroundColor(C.textSub)
                        Spacer()
                        Text("剩余 " + Fmt.sizeB(max(0, total - used)))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(C.textMain)
                    }
                    .padding(.top, 8)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - 我的资产卡

    @ViewBuilder
    private var assetsBox: some View {
        let valid = M.validAssets(M.mineAssets)
        let validCount = valid.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("我的资产")
                    .font(.system(size: 13))
                    .foregroundColor(C.textMid)
                Spacer()
                Text(valid.isEmpty ? "" : "可用 \(validCount) 张")
                    .font(.system(size: 12))
                    .foregroundColor(C.textSub)
            }
            if valid.isEmpty {
                Text("暂无可用资产")
                    .font(.system(size: 13))
                    .foregroundColor(C.textSub)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            } else if !assetsExpanded {
                // 1.2.21: 默认折叠——点开才显示明细
                Text("查看全部 \(valid.count) 项资产 ▾")
                    .font(.system(size: 13))
                    .foregroundColor(C.link)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .contentShape(Rectangle())
                    .onTapGesture { assetsExpanded = true }
            } else {
                let df = DateFormatter()
                let _ = df.setup("yyyy-MM-dd")
                ForEach(Array(valid.enumerated()), id: \.offset) { _, a in
                    HStack(spacing: 0) {
                        Text(a.name)
                            .font(.system(size: 14))
                            .foregroundColor(C.textMain)
                            .lineLimit(1)
                        Text(" ×\(a.count)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(C.link)
                        Spacer(minLength: 4)
                        Text(a.expireEnd > 0 ? df.string(from: Date(timeIntervalSince1970: Double(a.expireEnd))) + " 到期" : "长期有效")
                            .font(.system(size: 11))
                            .foregroundColor(C.textSub)
                        if a.name.contains("极速下载券") {
                            Text("使用")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(C.link)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(C.btnLight)
                                .clipShape(RoundedCornerShape(radius: 24, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                                .padding(.leading, 8)
                                .contentShape(Rectangle())
                                .onTapGesture { M.useSpeedTicket(a.name) }
                        }
                    }
                    .padding(.top, 7)
                    .padding(.bottom, 3)
                }
                Text("收起 ▴")
                    .font(.system(size: 13))
                    .foregroundColor(C.link)
                    .padding(.top, 8)
                    .contentShape(Rectangle())
                    .onTapGesture { assetsExpanded = false }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    // MARK: - 领取加速券 / 账号状态

    private var couponRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_transfer", size: 20, tint: Color(hex: 0x4097FF))
            Text("领取加速券")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text(M.couponStatusText)
                .font(.system(size: 13))
                .foregroundColor(Color(hex: M.couponStatusColor))
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { M.showCouponDialog() }
    }

    private var trialRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_transfer", size: 20, tint: Color(hex: 0xFF9800))
            Text("每日免费试用")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text(M.trialStatusText)
                .font(.system(size: 13))
                .foregroundColor(Color(hex: M.trialStatusColor))
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { M.showTrialDialog() }
    }

    private var riskColor: Color {
        switch M.mineRiskCode {
        case "ok": return C.teal
        case "limited": return C.orange
        case "invalid", "banned": return C.redErr
        default: return C.textSub
        }
    }

    private var riskRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_check", size: 20, tint: C.teal)
            Text("账号状态")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text(M.mineRiskText)
                .font(.system(size: 13))
                .foregroundColor(riskColor)
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { M.checkAccountAsync(true) }
    }

    // MARK: - 设置 / 检查更新 / 关于 / 退出

    private var settingsRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_settings", size: 20, tint: C.textMid)
            Text("设置")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text("›")
                .font(.system(size: 18))
                .foregroundColor(C.textLight)
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { M.sheet = .settings }
    }

    private var updateRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_refresh", size: 20, tint: C.textMid)
            Text("检查更新")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text("v" + UpdateManager.APP_VERSION_NAME)
                .font(.system(size: 12))
                .foregroundColor(C.textSub)
            Text("›")
                .font(.system(size: 18))
                .foregroundColor(C.textLight)
                .padding(.leading, 6)
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { UpdateManager.checkUpdate(showUpToDate: true) }
    }

    private var aboutRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_op_info", size: 20, tint: C.textMid)
            Text("关于 SZcloud")
                .font(.system(size: 15))
                .foregroundColor(C.textMain)
                .padding(.leading, 12)
            Spacer()
            Text("›")
                .font(.system(size: 18))
                .foregroundColor(C.textLight)
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture {
            M.alert = AlertKind(
                title: "关于 SZcloud",
                message: "SZcloud v\(UpdateManager.APP_VERSION_NAME)\n\n百度网盘：文件浏览、快速下载（多媒体路线 / 通用路线 / PCDN 通道）、上传、解压与本地文件管理。\n迅雷云盘：文件浏览、下载（10 路并发）、分享转存、磁力下载、每日试用加速。\n本地：解压（zip / 7z）、播放器（弹幕、投屏、画中画）、文件管理。",
                confirm: "好", cancel: nil, onConfirm: nil)
        }
    }

    private var logoutRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_op_delete", size: 20, tint: C.red)
            Text("退出登录")
                .font(.system(size: 15))
                .foregroundColor(C.red)
                .padding(.leading, 12)
            Spacer()
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .contentShape(Rectangle())
        .onTapGesture { M.confirmLogout() }
    }
}

private extension DateFormatter {
    func setup(_ fmt: String) {
        locale = Locale(identifier: "zh_CN")
        dateFormat = fmt
    }
}
