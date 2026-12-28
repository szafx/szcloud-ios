import SwiftUI
import UniformTypeIdentifiers

// MARK: - 文件导入协调（FAB 弹层的「照片/视频/文档/其他/伪装上传」→ ContentView 的 fileImporter）

final class ImportCenter: ObservableObject {
    static let shared = ImportCenter()
    @Published var show = false
    var pendingPoly = false
    var pendingTypes: [UTType] = [.item]

    private init() {}

    func request(poly: Bool, types: [UTType]) {
        pendingPoly = poly
        pendingTypes = types
        show = true
    }
}

// MARK: - SheetBody：所有底部弹层的内容分派

struct SheetBody: View {
    let kind: SheetKind

    var body: some View {
        switch kind {
        case .settings: SettingsSheet()
        case .coupon: CouponSheet()
        case .trial: TrialSheet()
        case .xlTrial: XunleiTrialSheet()
        case .playChoose(let f): PlayChooseSheet(f: f)
        case .sortSheet: SortSheet()
        case .filterSheet: FilterSheet()
        case .fabSheet: FabSheet()
        case .dirPicker(let opera, let items): DirPickerSheet(opera: opera, items: items)
        default: EmptyView()
        }
    }
}

// MARK: - 设置弹层（dialog_settings）

struct SettingsSheet: View {
    @ObservedObject var M = AppModel.shared
    @State private var limit: String = ""
    @State private var loggedIn: Bool = false

    var body: some View {
        SheetChrome(title: "设置", onClose: { AppModel.shared.sheet = nil }) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("账号")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                    Spacer()
                    Text(loggedIn ? "已登录" : "未登录")
                        .font(.system(size: 13))
                        .foregroundColor(C.textSub)
                    Text(loggedIn ? "切换账号" : "登录")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(C.link)
                        .padding(.leading, 10)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            AppModel.shared.sheet = nil
                            AppModel.shared.showLogin = true
                        }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 8)
                Hairline()
                // 1.2.24: 外观（跟随系统 / 浅色 / 深色）
                HStack(spacing: 0) {
                    Text("外观")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                    Spacer()
                    ForEach(["system", "light", "dark"], id: \.self) { key in
                        let on = M.appearance == key
                        Text(key == "system" ? "跟随系统" : (key == "light" ? "浅色" : "深色"))
                            .font(.system(size: 12, weight: on ? .bold : .regular))
                            .foregroundColor(on ? C.chipSelFg : C.textSub)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(on ? C.chipSelBg : C.chipBg)
                            .cornerRadius(8)
                            .padding(.leading, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { M.setAppearance(key) }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 8)
                Hairline()
                HStack(spacing: 0) {
                    Text("限速 KB/s（0 = 不限速）")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                    Spacer()
                    TextField("0", text: $limit)
                        .font(.system(size: 14))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                        .frame(width: 90)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 4)
                Text("下载目录：" + TaskManager.shared.downloadRoot().path)
                    .font(.system(size: 11))
                    .foregroundColor(C.textSub)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                PrimaryButton(title: "保存") { save() }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
            }
        }
        .onAppear {
            let lim = Prefs.speedLimitKB
            limit = lim > 0 ? String(lim) : ""
            loggedIn = !BaiduApi.cookie.isEmpty
        }
    }

    private func save() {
        var newLim = Int(limit.trimmingCharacters(in: .whitespaces)) ?? 0
        if newLim < 0 { newLim = 0 }
        Prefs.speedLimitKB = newLim
        AppModel.shared.showToast("已保存")
        AppModel.shared.sheet = nil
    }
}

// MARK: - 加速券弹层（dialog_coupon_sheet）

struct CouponSheet: View {
    @ObservedObject var M = AppModel.shared

    var body: some View {
        SheetChrome(title: "加速券", onClose: { M.sheet = nil }) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("今日加速券")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                    Spacer()
                    Text(stateText)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(stateColor)
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 10)
                Hairline()
                Text("使用说明")
                    .font(.system(size: 14))
                    .foregroundColor(C.textMain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                Text("· 领取成功后，加速券会自动放入「我的资产」\n· 下载文件时，在传输页底部点「用券加速」即可生效\n· 每张券可享 5 分钟极速下载，建议等下载开始后再使用，避免浪费\n· 加速券自领取起 3 天内有效，过期作废")
                    .font(.system(size: 13))
                    .foregroundColor(Color(hex: 0x8A94A6))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                PrimaryButton(title: btnText, disabled: btnDisabled) { action() }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 18)
            }
        }
    }

    private var queryFailed: Bool { M.couponErr != nil && M.couponState == "idle" }

    private var stateText: String {
        if queryFailed { return "查询失败" }
        if M.couponState == "done" { return "今日已领取 ✓" }
        if M.couponWant { return "领取中 · 剩 \(max(1, (M.couponRemain + 59) / 60)) 分钟" }
        return "未领取"
    }

    private var stateColor: Color {
        if queryFailed { return C.textSub }
        if M.couponState == "done" { return C.teal }
        if M.couponWant { return C.link }
        return C.textSub
    }

    private var btnText: String {
        if queryFailed { return "重试" }
        if M.couponState == "done" { return "今日已领取" }
        if M.couponWant { return "停止领取" }
        return "领取今日加速券"
    }

    private var btnDisabled: Bool { !queryFailed && M.couponState == "done" }

    private func action() {
        M.sheet = nil
        if queryFailed {
            M.couponStatusAt = 0
            M.showCouponDialog()
        } else if M.couponState == "done" {
            // disabled，不会到这
        } else if M.couponWant {
            M.couponAction("/coupon/stop", "已停止领取")
        } else {
            M.couponAction("/coupon/start", "已开始领取，完成后自动放入「我的资产」")
        }
    }
}

// MARK: - 每日免费试用弹层（pcs/adv leftover + callback 一键领取）

struct TrialSheet: View {
    @ObservedObject var M = AppModel.shared
    @State private var busy = false

    private var total: Int { M.trialRemains.filter { $0 > 0 }.reduce(0, +) }

    private var sumText: String {
        if !M.trialSheetOk { return "查询失败" }
        return total > 0 ? "今日可领 \(total) 次" : "今日已领完"
    }

    private var sumColor: Color {
        if !M.trialSheetOk { return C.textSub }
        return total > 0 ? C.link : C.teal
    }

    private func cntText(_ i: Int) -> String {
        let r = i < M.trialRemains.count ? M.trialRemains[i] : -1
        if r > 0 { return "剩 \(r) 次" }
        return r == 0 ? "已领完" : "—"
    }

    private func cntColor(_ i: Int) -> Color {
        let r = i < M.trialRemains.count ? M.trialRemains[i] : -1
        return r > 0 ? C.link : C.textSub
    }

    var body: some View {
        SheetChrome(title: "每日免费试用", onClose: { M.sheet = nil }) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("今日试用资格")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                    Spacer()
                    Text(sumText)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(sumColor)
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 10)
                Hairline()
                VStack(spacing: 0) {
                    ForEach(Array(BaiduApi.TRIAL_SIDS.enumerated()), id: \.offset) { i, _ in
                        HStack(spacing: 0) {
                            Text(BaiduApi.TRIAL_NAMES[i])
                                .font(.system(size: 14))
                                .foregroundColor(C.textMain)
                            Spacer()
                            Text(cntText(i))
                                .font(.system(size: 13))
                                .foregroundColor(cntColor(i))
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
                Text("· 领取后自动放入「我的资产」，传输页点「用券加速」即可生效\n· 每日 0 点刷新，每项每日有限次数，先领先得")
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: 0x8A94A6))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                if total > 0 {
                    PrimaryButton(title: busy ? "领取中…" : "一键领取全部（\(total) 次）", disabled: busy) {
                        busy = true
                        M.claimDailyTrials(M.trialRemains)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 18)
                } else {
                    LightButton(title: "今日已领完") { }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 18)
                }
            }
        }
    }
}

// MARK: - 视频选择卡（dialog_play_choose）

struct PlayChooseSheet: View {
    let f: BFile
    @ObservedObject var M = AppModel.shared

    var body: some View {
        SheetChrome(title: "视频", onClose: { M.sheet = nil }) {
            VStack(alignment: .leading, spacing: 0) {
                Text(f.name)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: 0x9097A5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text("▶  在线播放")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.textMain)
                    Text("多媒体通道 · 原画质 · 边下边播")
                        .font(.system(size: 12))
                        .foregroundColor(C.textSub)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .onTapGesture {
                    M.sheet = nil
                    M.playNetVideo(f)
                }
                Rectangle().fill(Color(hex: 0xF1F3F8)).frame(height: 1)
                    .padding(.horizontal, 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text("⬇  下载到本地")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.textMain)
                    Text("加入下载队列（自动选最快通道）")
                        .font(.system(size: 12))
                        .foregroundColor(C.textSub)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .onTapGesture {
                    M.sheet = nil
                    M.enqueueDownload(f)
                }
            }
            .padding(.bottom, 14)
        }
    }
}

// MARK: - 排序弹层（dialog_sort_sheet）

struct SortSheet: View {
    private static let optKV: [(String, String, Bool)] = [
        ("智能排序", "time", false),
        ("按修改时间（旧→新）", "time", true),
        ("按文件名（A→Z）", "name", true),
        ("按文件名（Z→A）", "name", false),
        ("按文件大小（大→小）", "size", false),
        ("按文件大小（小→大）", "size", true),
    ]

    @State private var pick: Int = 0
    @State private var onlyHere = false

    var body: some View {
        SheetChrome(title: "排序", onClose: { AppModel.shared.sheet = nil }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    CircleCheck(checked: onlyHere, size: 20)
                    Text("仅当前目录默认该排序")
                        .font(.system(size: 13))
                        .foregroundColor(C.textMain)
                    Spacer()
                }
                .padding(.leading, 18)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture { onlyHere.toggle() }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<SortSheet.optKV.count, id: \.self) { i in
                        Text(SortSheet.optKV[i].0)
                            .font(.system(size: 15, weight: i == pick ? .bold : .regular))
                            .foregroundColor(i == pick ? C.link : C.textMain)
                            .padding(.vertical, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { pick = i }
                    }
                }
                .padding(.leading, 22)
                .padding(.vertical, 6)
                HStack(spacing: 12) {
                    LightButton(title: "取消") { AppModel.shared.sheet = nil }
                    PrimaryButton(title: "确认") {
                        let o = SortSheet.optKV[pick]
                        Prefs.sortKey = o.1
                        Prefs.sortAsc = o.2
                        AppModel.shared.applyView()
                        AppModel.shared.sheet = nil
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)
            }
        }
        .onAppear {
            let k = Prefs.sortKey
            let asc = Prefs.sortAsc
            for (i, o) in SortSheet.optKV.enumerated() where o.1 == k && o.2 == asc {
                pick = i
                break
            }
        }
    }
}

// MARK: - 筛选弹层（dialog_filter_sheet）

struct FilterSheet: View {
    @State private var pick: String = "全部"

    var body: some View {
        SheetChrome(title: "筛选", onClose: { AppModel.shared.sheet = nil }) {
            VStack(alignment: .leading, spacing: 0) {
                Text("文件类型")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(C.textMain)
                    .padding(.leading, 18)
                    .padding(.top, 4)
                let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(AppModel.TYPE_NAMES, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 14, weight: pick == name ? .bold : .regular))
                            .foregroundColor(pick == name ? C.link : C.textMain)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(pick == name ? Color(hex: 0xEAF4FF) : Color(hex: 0xF7F8FA))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(pick == name ? C.link : Color.clear, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { pick = name }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                HStack(spacing: 12) {
                    LightButton(title: "重置") { pick = "全部" }
                    PrimaryButton(title: "确定") {
                        AppModel.shared.typeFilter = pick
                        AppModel.shared.applyView()
                        AppModel.shared.sheet = nil
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }
        }
        .onAppear { pick = AppModel.shared.typeFilter }
    }
}

// MARK: - FAB 上传弹层（dialog_fab_sheet）

struct FabSheet: View {
    @ObservedObject var M = AppModel.shared
    private let cells: [(String, String)] = [
        ("照片", "ic_up_photo"), ("视频", "ic_up_video"), ("文档", "ic_up_doc"), ("其他文件", "ic_up_other"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("上传文件")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(C.textMain)
                .padding(.leading, 18)
                .padding(.top, 18)
                .padding(.bottom, 4)
            HStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { i in
                    VStack(spacing: 5) {
                        Icon(name: cells[i].1, size: 44)
                        Text(cells[i].0)
                            .font(.system(size: 12))
                            .foregroundColor(C.textMid)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .onTapGesture { pickType(i) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            Hairline().padding(.leading, 18)
            HStack(spacing: 0) {
                Icon(name: "ic_ft_video", size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("视频头伪装上传")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.textMain)
                    Text("自动加视频头并改名 .mp4 · 下载可走多媒体快通道")
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: 0xA9B2C3))
                }
                .padding(.leading, 12)
                Spacer()
                Text("›")
                    .font(.system(size: 18))
                    .foregroundColor(C.textLight)
            }
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                M.sheet = nil
                ImportCenter.shared.request(poly: true, types: [.item])
            }
            Hairline().padding(.leading, 56)
            HStack(spacing: 0) {
                Icon(name: "ic_up_newfolder", size: 26)
                Text("新建文件夹")
                    .font(.system(size: 15))
                    .foregroundColor(C.textMain)
                    .padding(.leading, 12)
                Spacer()
            }
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                M.sheet = nil
                M.newNetFolder()
            }
            Color.clear.frame(height: 8)
        }
    }

    private func pickType(_ i: Int) {
        M.sheet = nil
        switch i {
        case 0: ImportCenter.shared.request(poly: false, types: [.image])
        case 1: ImportCenter.shared.request(poly: false, types: [.movie])
        case 2: ImportCenter.shared.request(poly: false, types: [.pdf, .text, .spreadsheet, .presentation])
        default: ImportCenter.shared.request(poly: false, types: [.item])
        }
    }
}

// MARK: - 复制到/移动到 目标目录选择（dialog_dir_picker + AlertDialog）

struct DirPickerSheet: View {
    let opera: String
    let items: [BFile]

    @State private var cur: String = "/"
    @State private var labels: [String] = ["加载中…"]
    @State private var targets: [String?] = [nil]

    private var move: Bool { opera == "move" }

    var body: some View {
        SheetChrome(title: move ? "移动到…" : "复制到…", onClose: { AppModel.shared.sheet = nil }) {
            VStack(alignment: .leading, spacing: 0) {
                Text("目标目录：" + cur)
                    .font(.system(size: 13))
                    .foregroundColor(Color(hex: 0x888888))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<labels.count, id: \.self) { i in
                            Text(labels[i])
                                .font(.system(size: 15))
                                .foregroundColor(targets[i] == nil ? C.textSub : C.textMain)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let t = targets[i] {
                                        cur = t
                                        load()
                                    }
                                }
                        }
                    }
                }
                .frame(maxHeight: 300)
                HStack(spacing: 12) {
                    LightButton(title: "取消") { AppModel.shared.sheet = nil }
                    PrimaryButton(title: move ? "移动到这里" : "复制到这里") {
                        let dest = cur
                        AppModel.shared.sheet = nil
                        AppModel.shared.doTransfer(opera, items, dest)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)
            }
        }
        .onAppear {
            cur = AppModel.shared.currentPath
            load()
        }
    }

    private func load() {
        let dir = cur
        labels = ["加载中…"]
        targets = [nil]
        DispatchQueue.global().async {
            do {
                let ls = try BaiduApi.listDir(dir)
                let dirs = ls.filter { $0.isDir }.sorted { $0.name.lowercased() < $1.name.lowercased() }
                DispatchQueue.main.async {
                    if cur != dir { return }
                    labels = []
                    targets = []
                    if dir != "/" {
                        labels.append("⤴ 上一级")
                        targets.append(BaiduApi.dirOf(dir))
                    }
                    for d in dirs {
                        labels.append("📁 " + d.name)
                        targets.append(d.path)
                    }
                    if labels.isEmpty {
                        labels.append("（没有子文件夹，可直接选当前目录）")
                        targets.append(nil)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if cur != dir { return }
                    labels = ["加载失败：" + ((error as? IOException)?.message ?? error.localizedDescription)]
                    targets = [nil]
                }
            }
        }
    }
}

// MARK: - 删除下载记录对话框（dialog_clear_tasks，居中卡片）

struct ClearTasksDialog: View {
    let ids: [String]?
    @State private var checked = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("删除下载记录")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(C.textMain)
                    .padding(.top, 22)
                HStack(spacing: 10) {
                    CircleCheck(checked: checked, size: 20)
                    Text("同时删除本地文件")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                }
                .padding(.top, 18)
                .contentShape(Rectangle())
                .onTapGesture { checked.toggle() }
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x5A6474))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { AppModel.shared.sheet = nil }
                    Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                    Text("确定")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.link)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { confirm() }
                }
                .padding(.top, 16)
            }
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
    }

    private func confirm() {
        let tm = TaskManager.shared
        for t in tm.list() {
            let target: Bool
            if let ids = ids { target = ids.contains(t.id) }
            else {
                target = !(t.status == BFTask.QUEUED || t.status == BFTask.PREPARING || t.status == BFTask.DOWNLOADING)
            }
            if !target { continue }
            if checked && t.status == BFTask.DONE {
                let f = tm.downloadDir().appendingPathComponent(t.saveName.isEmpty ? t.name : t.saveName)
                try? FileManager.default.removeItem(at: f)
            }
            tm.remove(t)
        }
        AppModel.shared.sheet = nil
    }
}

// MARK: - 1.2.47: 删除迅雷任务记录对话框（对齐 ClearTasksDialog）

struct ClearXlTasksDialog: View {
    let ids: [String]?
    @State private var checked = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("删除下载记录")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(C.textMain)
                    .padding(.top, 22)
                HStack(spacing: 10) {
                    CircleCheck(checked: checked, size: 20)
                    Text("同时删除本地文件")
                        .font(.system(size: 14))
                        .foregroundColor(C.textMain)
                }
                .padding(.top, 18)
                .contentShape(Rectangle())
                .onTapGesture { checked.toggle() }
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x5A6474))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { AppModel.shared.sheet = nil }
                    Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 0.5, height: 22)
                    Text("确定")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(C.link)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { confirm() }
                }
                .padding(.top, 16)
            }
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
    }

    private func confirm() {
        let xm = XunleiManager.shared
        let fm = FileManager.default
        for t in xm.list() {
            let target: Bool
            if let ids = ids { target = ids.contains(t.id) }
            else {
                target = !(t.status == XunleiManager.QUEUED || t.status == XunleiManager.PREPARING || t.status == XunleiManager.DOWNLOADING)
            }
            if !target { continue }
            if checked && t.status == XunleiManager.DONE {
                if !t.saveFile.isEmpty {
                    try? fm.removeItem(atPath: t.saveFile)
                } else if t.isMagnet, !t.name.isEmpty, t.name != "磁力任务" {
                    // 磁力（webtorrent）：文件在 Download/迅雷云盘/<torrent名>/ 下
                    let d = xm.downloadDir().appendingPathComponent(t.name)
                    try? fm.removeItem(at: d)
                }
            }
            xm.remove(t)   // remove → cancel → abortStreamers（正在下的立刻停）
        }
        AppModel.shared.sheet = nil
    }
}

// MARK: - 上传模式选择（AlertDialog 列表）

struct UploadModeDialog: View {
    let files: [URL]

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("上传 \(files.count) 项到网盘 \(AppModel.shared.currentPath)")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(C.textMain)
                    .multilineTextAlignment(.center)
                    .padding(.top, 22)
                    .padding(.horizontal, 20)
                VStack(spacing: 0) {
                    Text("普通上传")
                        .font(.system(size: 15))
                        .foregroundColor(C.textMain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                        .onTapGesture { pick(false) }
                    Hairline().padding(.leading, 22)
                    Text("视频头伪装 → .mp4（可走多媒体快通道）")
                        .font(.system(size: 15))
                        .foregroundColor(C.textMain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                        .onTapGesture { pick(true) }
                }
                .padding(.top, 10)
                Hairline()
                Text("取消")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(C.link)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { AppModel.shared.sheet = nil }
            }
            .frame(width: 300)
            .background(C.bg)
            .cornerRadius(14)
        }
    }

    private func pick(_ poly: Bool) {
        let dest = AppModel.shared.currentPath
        AppModel.shared.sheet = nil
        UploadCenter.shared.startUpload(files, poly: poly, destDir: dest)
    }
}

// MARK: - 使用极速下载券（AlertDialog 列表）

struct BoostPickerDialog: View {
    @ObservedObject var M = AppModel.shared

    private var active: Bool { M.hasActiveTasks() }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea()
                .onTapGesture { M.sheet = nil }
            VStack(spacing: 0) {
                SheetChrome(title: "用券加速", onClose: { M.sheet = nil }) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Text("下一张加速券")
                                .font(.system(size: 14))
                                .foregroundColor(C.textMain)
                            Spacer()
                            Text(M.boostNextName.isEmpty ? "—" : M.boostNextName)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(C.link)
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                        Hairline()
                        Text(M.boostNextCount > 0 ? "共 \(M.boostNextCount) 张加速特权可用（按到期顺序使用）" : "")
                            .font(.system(size: 12))
                            .foregroundColor(C.textSub)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                        Text("· 按到期顺序使用最先过期的一张\n· 使用后立即开启极速下载，传输页显示剩余时间\n· 建议在下载进行中使用，避免空转浪费")
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: 0x8A94A6))
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.top, 6)
                        if !active {
                            Text("⚠ 当前没有进行中的下载任务，请先开始下载后再使用")
                                .font(.system(size: 12))
                                .foregroundColor(C.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18)
                                .padding(.top, 8)
                            LightButton(title: "开始下载后可用") { }
                                .padding(.horizontal, 16)
                                .padding(.top, 12)
                                .padding(.bottom, 18)
                        } else {
                            PrimaryButton(title: "立即使用") {
                                M.sheet = nil
                                M.doConsumeSpeedTicket(M.boostNextName)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 18)
                        }
                    }
                }
            }
            .background(
                RoundedCornerShape(radius: 16, corners: [.topLeft, .topRight])
                    .fill(C.bg)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }
}
