import SwiftUI

/// 传输页（复刻安卓 pageTasks：任务胶囊 / 日期分组任务卡 / 多选 / 用券加速条 / 剩余空间）
/// 1.2.47: 按 provider 分隔——百度模式只看百度任务、迅雷模式只看迅雷任务（各自日期分组，互不相通）
struct TransferPage: View {
    @ObservedObject var M = AppModel.shared
    @ObservedObject var tick = Ticker.shared
    @ObservedObject var xlm = XunleiManager.shared        // 1.2.44: 迅雷任务
    @ObservedObject var xlT = XunleiTrialModel.shared     // 1.2.47: 迅雷试用（底部加速条）

    private var isXl: Bool { M.provider == "xunlei" }

    private enum Row: Identifiable {
        case header(String)
        case task(BFTask)
        case xlTask(XlTask)
        var id: String {
            switch self {
            case .header(let s): return "h-\(s)"
            case .task(let t): return "t-\(t.id)"
            case .xlTask(let t): return "x-\(t.id)"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar.frame(height: 48)
            downloadTabRow
            safeLine
            chipsRow
            filterLine
            ZStack {
                taskList
                if rows.isEmpty { emptyBox }
                if M.taskSelMode {
                    VStack(spacing: 0) {
                        Spacer()
                        taskSelBar
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if isXl {
                xlTrialBar
            } else {
                boostBar
            }
            storageRow
        }
        .onAppear {
            if isXl { xlT.refreshIfStale() } else { M.maybeRefreshBoostTickets() }
        }
        .onReceive(tick.$n) { _ in
            if M.tab == 1 {
                if isXl { xlT.refreshIfStale() } else { M.maybeRefreshBoostTickets() }
            }
        }
    }

    // MARK: - 数据

    private var allTasks: [BFTask] { TaskManager.shared.list() }
    private var xlTasks: [XlTask] { XunleiManager.shared.list() }

    private var hasActive: Bool {
        if isXl {
            return xlTasks.contains {
                $0.status == XunleiManager.QUEUED || $0.status == XunleiManager.PREPARING || $0.status == XunleiManager.DOWNLOADING
            }
        }
        return allTasks.contains {
            $0.status == BFTask.QUEUED || $0.status == BFTask.PREPARING || $0.status == BFTask.DOWNLOADING
        }
    }

    private var totalSpeed: Int64 {
        if isXl {
            return xlTasks.filter { $0.status == XunleiManager.DOWNLOADING }.reduce(Int64(0)) { $0 + $1.speed }
        }
        return allTasks.filter { $0.status == BFTask.DOWNLOADING }.reduce(0) { $0 + $1.speed }
    }

    /// 1.2.20: 总下载进度（全部进行中任务 done/size 合计）%；1.2.47: 按 provider 分隔
    private var totalProgressPct: Int? {
        if isXl {
            let act = xlTasks.filter {
                $0.status == XunleiManager.QUEUED || $0.status == XunleiManager.PREPARING || $0.status == XunleiManager.DOWNLOADING
            }
            let totalSize = act.reduce(Int64(0)) { $0 + max(0, $1.size) }
            guard totalSize > 0 else { return nil }
            let totalDone = act.reduce(Int64(0)) { $0 + max(0, $1.done) }
            return Int(min(100, max(0, totalDone * 100 / totalSize)))
        }
        let act = allTasks.filter {
            $0.status == BFTask.QUEUED || $0.status == BFTask.PREPARING || $0.status == BFTask.DOWNLOADING
        }
        let totalSize = act.reduce(Int64(0)) { $0 + max(0, $1.size) }
        guard totalSize > 0 else { return nil }
        let totalDone = act.reduce(Int64(0)) { $0 + max(0, $1.done) }
        return Int(min(100, max(0, totalDone * 100 / totalSize)))
    }

    /// 左上角标题：有进行中任务时「下载中 <总进度%> · <总速度>」（官方 App 传输页同款）
    private var titleText: String {
        guard hasActive else { return "传输列表" }
        var s = "下载中"
        if let p = totalProgressPct { s += " \(p)%" }
        let sp = totalSpeed
        if sp > 0 { s += " · " + fmtSpeed(sp) }
        return s
    }

    /// 当前 provider 下可多选/全选的任务 id
    private var curTaskIds: [String] {
        if isXl { return xlTasks.map { $0.id } }
        return allTasks.map { $0.id }
    }

    private var rows: [Row] {
        var out: [Row] = []
        var lastHeader: String? = nil
        let fullFmt = DateFormatter()
        fullFmt.locale = Locale(identifier: "zh_CN")
        fullFmt.dateFormat = "yyyyMMdd"
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "zh_CN")
        dayFmt.dateFormat = "MM-dd"
        let now = Date()
        let today = fullFmt.string(from: now)
        let yesterday = fullFmt.string(from: now.addingTimeInterval(-86400))
        func headerOf(_ ts: Int64) -> String {
            let d = fullFmt.string(from: Date(timeIntervalSince1970: Double(ts) / 1000))
            if d == today { return "今天" }
            if d == yesterday { return "昨天" }
            return dayFmt.string(from: Date(timeIntervalSince1970: Double(ts) / 1000))
        }
        if isXl {
            // 1.2.47: 迅雷任务同款日期分组（完成→doneAt；进行中/失败→当前时间=今天）
            for t in xlTasks.reversed() {
                let st = t.status
                if M.taskFilter == "done" && st != XunleiManager.DONE { continue }
                if M.taskFilter == "run" && (st == XunleiManager.DONE || st == XunleiManager.FAILED || st == XunleiManager.CANCELED) { continue }
                if M.taskFilter == "fail" && !(st == XunleiManager.FAILED || st == XunleiManager.CANCELED) { continue }
                let ts = (st == XunleiManager.DONE && t.doneAt > 0) ? t.doneAt : Int64(Date().timeIntervalSince1970 * 1000)
                let header = headerOf(ts)
                if header != lastHeader {
                    out.append(.header(header))
                    lastHeader = header
                }
                out.append(.xlTask(t))
            }
            return out
        }
        for t in allTasks.reversed() {
            let st = t.status
            if M.taskFilter == "done" && st != BFTask.DONE { continue }
            if M.taskFilter == "run" && (st == BFTask.DONE || st == BFTask.FAILED || st == BFTask.CANCELED) { continue }
            if M.taskFilter == "fail" && !(st == BFTask.FAILED || st == BFTask.CANCELED) { continue }
            let ts = (st == BFTask.DONE && t.doneAt > 0) ? t.doneAt : Int64(Date().timeIntervalSince1970 * 1000)
            let header = headerOf(ts)
            if header != lastHeader {
                out.append(.header(header))
                lastHeader = header
            }
            out.append(.task(t))
        }
        return out
    }

    // MARK: - 顶栏

    private var topBar: some View {
        Group {
            if M.taskSelMode {
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(C.link)
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { exitTaskSel() }
                    Text("已选中\(M.taskSelected.count)项")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(C.textMain)
                        .frame(maxWidth: .infinity)
                    Text("全选")
                        .font(.system(size: 15))
                        .foregroundColor(C.link)
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.taskSelected = curTaskIds }
                }
                .padding(.horizontal, 12)
            } else {
                HStack(spacing: 0) {
                    Text(titleText)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(C.textMain)
                    Spacer()
                    Text("全部清除")
                        .font(.system(size: 13))
                        .foregroundColor(C.link)
                        .padding(6)
                        .contentShape(Rectangle())
                        .onTapGesture { clearAllTap() }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var downloadTabRow: some View {
        HStack {
            VStack(spacing: 3) {
                Text("下载")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(C.tabDark)
                    .padding(.horizontal, 2)
                Rectangle().fill(C.link).frame(width: 18, height: 2.5)
            }
            Spacer()
        }
        .padding(.leading, 16)
        .padding(.top, 2)
    }

    private var safeLine: some View {
        Text(isXl ? "ⓘ 迅雷云盘单任务 10 路并发 · 磁力走内置引擎" : "ⓘ 单任务串行下载 · 触发限频自动冷却")
            .font(.system(size: 11))
            .foregroundColor(C.blue2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
            .padding(.top, 10)
    }

    // MARK: - 状态胶囊

    private var chipsRow: some View {
        let allCount = isXl ? xlTasks.count : allTasks.count
        let done = isXl
            ? xlTasks.filter { $0.status == XunleiManager.DONE }.count
            : allTasks.filter { $0.status == BFTask.DONE }.count
        let fail = isXl
            ? xlTasks.filter { $0.status == XunleiManager.FAILED || $0.status == XunleiManager.CANCELED }.count
            : allTasks.filter { $0.status == BFTask.FAILED || $0.status == BFTask.CANCELED }.count
        let run = allCount - done - fail
        let items: [(String, String)] = [
            ("全部任务", "all"), ("已完成(\(done))", "done"), ("进行中(\(run))", "run"), ("任务失败(\(fail))", "fail"),
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.1) { it in
                    let sel = M.taskFilter == it.1
                    Text(it.0)
                        .font(.system(size: 12, weight: sel ? .bold : .regular))
                        .foregroundColor(sel ? C.chipSelFg : C.textSub)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(sel ? C.chipSelBg : C.chipBg)
                        .cornerRadius(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.taskFilter = it.1 }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 10)
    }

    private var filterLine: some View {
        HStack(spacing: 0) {
            Text("全部文件")
                .font(.system(size: 12))
                .foregroundColor(C.textGray)
            Spacer()
            Text("同时下载数: 1 ∨")
                .font(.system(size: 12))
                .foregroundColor(C.link)
                .onTapGesture {
                    M.showToast(isXl ? "迅雷云盘单任务 10 路并发（任务队列串行），不可修改" : "严格单任务串行（防风控），不可修改")
                }
            Rectangle().fill(Color(hex: 0xE3E7EE)).frame(width: 1, height: 10)
                .padding(.horizontal, 10)
            Text("全部清除")
                .font(.system(size: 12))
                .foregroundColor(C.link)
                .contentShape(Rectangle())
                .onTapGesture { clearAllTap() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func clearAllTap() {
        M.sheet = isXl ? .clearXlTasks(ids: nil) : .clearTasks(ids: nil)
    }

    // MARK: - 任务列表

    private var taskList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    switch row {
                    case .header(let h):
                        Text(h)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(C.textMain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 16)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                    case .task(let t):
                        SwipeDelete(onDelete: { deleteTask(t) }) { taskRow(t) }
                    case .xlTask(let t):
                        SwipeDelete(onDelete: { deleteXlTask(t) }) { XlTaskRow(t: t) }
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var emptyBox: some View {
        VStack(spacing: 14) {
            Icon(name: "ic_empty_transfer", size: 90)
            Text("暂无下载任务")
                .font(.system(size: 14))
                .foregroundColor(C.textSub)
        }
    }

    private func fmtSpeed(_ bps: Int64) -> String {
        if bps <= 0 { return "0 B/s" }
        if bps < 1024 { return "\(bps) B/s" }
        if bps < 1048576 { return String(format: "%.0f KB/s", Double(bps) / 1024.0) }
        return String(format: "%.1f MB/s", Double(bps) / 1048576.0)
    }

    /// 1.2.21: 剩余时间（秒）→「45 秒 / 12 分 / 1 小时 5 分」
    private func fmtEta(_ sec: Int64) -> String {
        if sec < 60 { return "\(max(1, sec)) 秒" }
        if sec < 3600 { return "\(sec / 60) 分" }
        return "\(sec / 3600) 小时 \((sec % 3600) / 60) 分"
    }

    /// 1.2.24: 本次下载会话的实时平均速度 = (done - runStartDone) / 已跑时长
    private func avgSpeed(_ t: BFTask) -> Double {
        let el = Date().timeIntervalSince1970 - t.runStartAt
        guard t.runStartAt > 0, el >= 2 else { return 0 }
        let bytes = t.done - t.runStartDone
        guard bytes > 0 else { return 0 }
        return Double(bytes) / el
    }

    /// 路线胶囊（有底色小标签）：多媒体=青绿 通用=紫 PCDN=橙 普通=灰（只在下载中显示，完成行不显示）
    private func routePill(_ r: String) -> some View {
        let c: Color = r == TaskManager.ROUTE_FAST ? Color(hex: 0x00A88F)
            : (r == TaskManager.ROUTE_GENERAL ? Color(hex: 0x7C4DFF)
            : (r == TaskManager.ROUTE_PCDN ? Color(hex: 0xFF9800) : Color(hex: 0x8A94A6)))
        return Text(r)
            .font(.system(size: 10))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(c))
    }

    private func taskRow(_ t: BFTask) -> some View {
        let checked = M.taskSelMode && M.taskSelected.contains(t.id)
        let st = t.status
        let running = st == BFTask.DOWNLOADING || st == BFTask.PREPARING
        let paused = st == BFTask.PAUSED
        let showProg = (running || paused) && t.size > 0
        let name = t.saveName.isEmpty ? t.name : t.saveName
        let showCircle = M.taskSelMode || st == BFTask.DONE

        var progText = ""
        if running || paused {
            // 1.2.25: 行1 只留 文件大小（速度/ETA 挪副行）
            progText = Fmt.sizeB(t.done) + "/" + Fmt.sizeB(t.size)
        }
        var sub = ""
        var subShow = true
        var subColor = Color(hex: 0xA9B2C3)
        switch st {
        case BFTask.DONE:
            let ts = t.doneAt > 0 ? t.doneAt : Int64(Date().timeIntervalSince1970 * 1000)
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "MM-dd"
            sub = Fmt.sizeB(t.size > 0 ? t.size : t.done) + " " + f.string(from: Date(timeIntervalSince1970: Double(ts) / 1000)) + " 下载到:百度网盘 ›"
        case BFTask.QUEUED: sub = "等待中"
        case BFTask.PREPARING: sub = "获取快链中…"
        case BFTask.DOWNLOADING, BFTask.PAUSED:
            // 1.2.25: 副行 = 「速度 · 剩 X · note」（行1 只留 胶囊+大小）
            var parts: [String] = []
            if st == BFTask.DOWNLOADING {
                if t.speed > 0 { parts.append(fmtSpeed(t.speed)) }
                let remain = t.size - t.done
                if remain > 0 && t.speed > 0 {
                    let av = avgSpeed(t)   // ETA 用本次会话的实时平均速度
                    let est = av > 0 ? av : Double(t.speed)
                    if est > 0 { parts.append("剩 " + fmtEta(Int64(Double(remain) / est))) }
                }
            } else {
                parts.append("已暂停")
            }
            if !t.note.isEmpty { parts.append(t.note) }
            // 1.2.26: 启动链还没有速度时的占位提示（否则副行为空，像没反应）
            if parts.isEmpty && st == BFTask.DOWNLOADING { parts.append("连接节点中…") }
            sub = parts.joined(separator: " · ")
            subShow = !sub.isEmpty
        case BFTask.FAILED:
            sub = t.error.isEmpty ? "下载失败" : t.error
            subColor = C.red
        default: sub = "已取消"
        }
        if subShow && !t.note.isEmpty && st != BFTask.FAILED
            && st != BFTask.DOWNLOADING && st != BFTask.PAUSED { sub += " · " + t.note }

        return HStack(spacing: 0) {
            Icon(name: FileIcons.listIcon(name: name), size: 42)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 15))
                    .foregroundColor(C.textMain)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showProg {
                    // 不用 GeometryReader 闭包（真机实测：闭包只按首帧(t.done=0)求值、进度不动）——
                    // 用 overlay + scaleEffect(x:) 画填充，参数是 body 直读值，每 tick 必更新
                    let frac = max(0.0, min(1.0, Double(t.done) / Double(max(1, t.size))))
                    RoundedRectangle(cornerRadius: 1.5).fill(C.progressTrack)
                        .frame(height: 3)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color(hex: 0x2E8FFF))
                                .scaleEffect(x: CGFloat(frac), y: 1, anchor: .leading)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 1.5))
                        .padding(.top, 7)
                }
                if running || paused {
                    // 1.2.25: 行1 = 路线胶囊 + 文件大小（胶囊在最前）
                    HStack(spacing: 6) {
                        if !t.route.isEmpty { routePill(t.route) }
                        Text(progText)
                            .font(.system(size: 11))
                            .foregroundColor(Color(hex: 0xA9B2C3))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 5)
                }
                if subShow {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundColor(subColor)
                        .lineLimit(1)
                        .padding(.top, 3)
                }
            }
            .padding(.leading, 12)
            Spacer(minLength: 0)
            // 1.2.20: 进度百分比（进度条后/暂停按钮前）
            if showProg {
                Text("\(Int(min(100, Double(t.done) * 100.0 / Double(max(1, t.size)))))%")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(hex: 0x8A94A6))
                    .padding(.trailing, 4)
            }
            if showCircle {
                CircleCheck(checked: checked, size: 22)
                    .frame(width: 42, height: 46)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if M.taskSelMode { toggleTaskSel(t.id) }
                        else { enterTaskSel(t) }
                    }
            } else {
                ZStack {
                    Circle().fill(Color(hex: 0xEAF4FF)).frame(width: 30, height: 30)
                    Icon(name: toggleIcon(st), size: 18, tint: Color(hex: 0x2E8FFF))
                }
                .frame(width: 42, height: 46)
                .contentShape(Rectangle())
                .onTapGesture { toggleTask(t) }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(checked ? C.selRow : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if M.taskSelMode { toggleTaskSel(t.id) }
            else { openTaskAny(t) }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            if !M.taskSelMode { enterTaskSel(t) }
        }
    }

    private func toggleIcon(_ st: String) -> String {
        if st == BFTask.DOWNLOADING || st == BFTask.PREPARING || st == BFTask.QUEUED { return "ic_op_pause" }
        if st == BFTask.PAUSED { return "ic_op_play" }
        return "ic_op_retry"
    }

    // MARK: - 任务交互

    private func enterTaskSel(_ t: BFTask) {
        if M.taskSelMode { return }
        M.taskSelMode = true
        M.taskSelected = [t.id]
    }

    private func toggleTaskSel(_ id: String) {
        if let i = M.taskSelected.firstIndex(of: id) { M.taskSelected.remove(at: i) }
        else { M.taskSelected.append(id) }
        // 取消勾选到空 → 退出多选（底部操作栏消失；同网盘）
        if M.taskSelected.isEmpty { exitTaskSel() }
    }

    private func exitTaskSel() {
        M.taskSelMode = false
        M.taskSelected = []
    }

    private func toggleTask(_ t: BFTask) {
        let tm = TaskManager.shared
        if t.status == BFTask.DOWNLOADING || t.status == BFTask.PREPARING || t.status == BFTask.QUEUED {
            tm.pause(t)
        } else if t.status == BFTask.PAUSED {
            tm.resume(t)
        } else if t.status == BFTask.FAILED || t.status == BFTask.CANCELED {
            tm.retry(t)
        }
    }

    private func openTaskAny(_ t: BFTask) {
        if t.status != BFTask.DONE {
            // 行本体点击 = 右侧圆钮同款：下载中→暂停 / 已暂停→继续 / 失败→重试
            toggleTask(t)
            return
        }
        // 已完成 → 跳到「本地」的百度网盘目录（1.2.46: 文件都在 Download/百度网盘；在本地页点文件名才解压/播放）
        M.localCur = TaskManager.shared.downloadDir()
        M.switchTab(2)
    }

    /// 1.2.47: 左滑删除（百度）——下载中删除 = 立刻停止并移除记录（本地已完成文件保留）
    private func deleteTask(_ t: BFTask) {
        if M.taskSelMode { return }
        TaskManager.shared.remove(t)
        M.showToast("已删除任务记录")
    }

    /// 1.2.47: 左滑删除（迅雷）——下载中/cancel → abortStreamers → 移除记录
    private func deleteXlTask(_ t: XlTask) {
        if M.taskSelMode { return }
        XunleiManager.shared.remove(t)
        M.showToast("已删除任务记录")
    }

    private func askRedownload(_ t: BFTask, _ name: String) {
        M.alert = AlertKind(title: "文件不存在",
                            message: "本地文件「\(name)」已被删除。\n是否重新下载？",
                            confirm: "重新下载", cancel: "取消", onConfirm: {
            TaskManager.shared.redownload(t)
            AppModel.shared.showToast("已重新加入下载队列")
            AppModel.shared.switchTab(1)
        })
    }

    private func taskSelOp(_ op: String) {
        let ids = M.taskSelected
        if ids.isEmpty { return }
        if isXl {
            let xm = XunleiManager.shared
            for t in xm.list() where ids.contains(t.id) {
                switch op {
                case "pause":
                    if t.status == XunleiManager.QUEUED || t.status == XunleiManager.PREPARING || t.status == XunleiManager.DOWNLOADING { xm.pause(t) }
                case "resume": if t.status == XunleiManager.PAUSED { xm.resume(t) }
                case "retry": if t.status == XunleiManager.FAILED || t.status == XunleiManager.CANCELED { xm.retry(t) }
                default: break
                }
            }
            if op == "delete" {
                let del = ids
                exitTaskSel()
                M.sheet = .clearXlTasks(ids: del)
                return
            }
            exitTaskSel()
            return
        }
        let tm = TaskManager.shared
        for t in tm.list() where ids.contains(t.id) {
            switch op {
            case "pause": tm.pause(t)
            case "resume": if t.status == BFTask.PAUSED { tm.resume(t) }
            case "retry": if t.status == BFTask.FAILED || t.status == BFTask.CANCELED { tm.retry(t) }
            default: break
            }
        }
        if op == "delete" {
            let del = ids
            exitTaskSel()
            M.sheet = .clearTasks(ids: del)
            return
        }
        exitTaskSel()
    }

    private var taskSelBar: some View {
        VStack(spacing: 0) {
            Hairline(color: C.barBorder)   // 1.2.24: 加深界限线 + 浅灰底，与白底底部导航区分
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_pause", label: "暂停") { taskSelOp("pause") }
                OpButton(icon: "ic_op_play", label: "开始") { taskSelOp("resume") }
                OpButton(icon: "ic_op_retry", label: "重试") { taskSelOp("retry") }
                OpButton(icon: "ic_op_delete", label: "删除") { taskSelOp("delete") }
            }
            .frame(height: 59)
        }
        .background(C.barBg)
    }

    // MARK: - 迅雷试用条（1.2.47: 对齐百度「用券加速」底部条——有进行中下载时一键开 60 秒试用）

    private var xlTrialBar: some View {
        Group {
            if XunleiApi.isLoggedIn {
                let left = xlT.trialUntil.map { Int64($0.timeIntervalSinceNow * 1000) } ?? 0
                if left > 0 {
                    HStack(spacing: 0) {
                        Text("⚡ 试用加速中 · 剩余 " + Fmt.countdown(left))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(C.teal)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                } else if xlT.remaining > 0 {
                    HStack(spacing: 0) {
                        Text("⚡ 您有 \(xlT.remaining) 次云盘高速下载试用机会")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(C.textMain)
                        Spacer()
                        if hasActive {
                            Text("立即试用")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(C.link)
                                .cornerRadius(24)
                                .contentShape(Rectangle())
                                .onTapGesture { xlT.consume() }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                } else if let cd = xlT.cooldownUntil {
                    HStack(spacing: 0) {
                        Text("⚡ 云盘高速下载试用 · 下次可用 " + XunleiTrialModel.hms(cd) + " 后")
                            .font(.system(size: 13))
                            .foregroundColor(C.textSub)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                }
            }
        }
    }

    // MARK: - 加速券条（百度）

    private var ticketCount: Int { M.boostTickets.reduce(0) { $0 + $1.count } }

    private var boostBar: some View {
        Group {
            let left = Prefs.boostUntil - Int64(Date().timeIntervalSince1970 * 1000)
            if !BaiduApi.cookie.isEmpty && (left > 0 || ticketCount > 0) {
                HStack(spacing: 0) {
                    Text(left > 0 ? "⚡ 极速下载中 · 剩余 " + Fmt.countdown(left) : "⚡ 极速下载券 ×\(ticketCount) 可用")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(left > 0 ? C.teal : C.textMain)
                    Spacer()
                    if left <= 0 && hasActive {
                        Text("用券加速")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(C.link)
                            .cornerRadius(24)
                            .contentShape(Rectangle())
                            .onTapGesture { M.showBoostDialog() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 2)
            }
        }
    }

    private var storageRow: some View {
        HStack(spacing: 8) {
            Text("手机剩余空间：" + storageText)
                .font(.system(size: 11))
                .foregroundColor(C.textSub)
            Text("点击管理")
                .font(.system(size: 11))
                .foregroundColor(C.link)
                .contentShape(Rectangle())
                .onTapGesture { M.showLocalStorage() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var storageText: String {
        if let v = try? M.localRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            let free = v.volumeAvailableCapacityForImportantUsage ?? 0
            let total = Int64(v.volumeTotalCapacity ?? 0)
            return Fmt.sizeB(free) + "/" + Fmt.sizeB(total)
        }
        return "—"
    }
}

// MARK: - 1.2.47: 左滑显示「删除」按钮（对齐百度 App 传输列表交互）

struct SwipeDelete<Content: View>: View {
    let onDelete: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var offset: CGFloat = 0

    private let btnW: CGFloat = 72

    var body: some View {
        ZStack(alignment: .trailing) {
            // 背景红色删除钮（只在左滑后露出）
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("删除")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: btnW)
                    .frame(maxHeight: .infinity)
                    .background(Color(hex: 0xF4514C))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.12)) { offset = 0 }
                        onDelete()
                    }
            }
            content()
                .background(C.bg)
                .offset(x: offset)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { v in
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            let base: CGFloat = offset < 0 ? -btnW : 0
                            offset = max(-btnW, min(0, base + v.translation.width))
                        }
                        .onEnded { v in
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            withAnimation(.easeOut(duration: 0.12)) {
                                offset = offset < -btnW * 0.45 ? -btnW : 0
                            }
                        }
                )
            if offset < 0 {
                // 已展开：点内容区=收起（透明覆盖层；右侧 72pt 留给删除按钮）
                HStack(spacing: 0) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.12)) { offset = 0 }
                        }
                    Color.clear.frame(width: btnW).allowsHitTesting(false)
                }
            }
        }
        .clipped()
    }
}
