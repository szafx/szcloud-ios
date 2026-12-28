import SwiftUI
import Foundation
import UIKit

/// 全局状态（对应安卓 MainActivity 的全部字段与逻辑）
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // ---------- 全局 ----------
    @Published var tab = 0                    // 0 网盘 1 传输 2 本地 3 我的
    @Published var toast: ToastInfo? = nil    // 轻提示
    @Published var sheet: SheetKind? = nil    // 底部弹层
    @Published var alert: AlertKind? = nil    // 确认/输入框
    @Published var playerRoute: PlayerRoute? = nil  // 打开播放器
    @Published var showLogin = false                 // 打开登录页（WKWebView）

    // ---------- 1.2.24: 外观（跟随系统/浅色/深色） ----------
    @Published var appearance: String = Prefs.appearance
    var colorSchemeOverride: ColorScheme? {
        appearance == "light" ? .light : (appearance == "dark" ? .dark : nil)
    }
    func setAppearance(_ a: String) {
        Prefs.appearance = a
        appearance = a
    }

    struct ToastInfo: Identifiable { let id = UUID(); let text: String }
    struct PlayerRoute: Identifiable {
        let id = UUID()
        let spec: PlayerSpec
    }
    struct PlayerSpec {
        var netMode = false
        var path: String = ""              // 本地路径（netMode=false）
        var netPath: String = ""           // 网盘路径（netMode=true）
        var title: String = ""
        var playlist: [String] = []
        var index = 0
    }

    // ---------- 网盘页 ----------
    @Published var provider = Prefs.provider        // 1.2.44: "baidu" / "xunlei"
    @Published var currentPath = "/"
    @Published var currentFiles: [BFile] = []
    @Published var viewFiles: [BFile] = []       // 排序/过滤后的可见列表
    @Published var searchResults: [BFile] = []
    @Published var recentList: [BFile] = []
    @Published var netSearchMode = false
    @Published var netSearchKey = ""
    @Published var recentMode = false
    @Published var searchQuery = ""
    @Published var typeFilter = "全部"
    @Published var gridMode = false
    @Published var selMode = false
    @Published var selectedPaths: [String] = []
    @Published var chromeCollapsed = false
    @Published var loading = false
    @Published var scanning = false
    @Published var emptyText: String = ""
    @Published var emptyVisible = false
    @Published var showScrollThumb = false

    static let TYPE_NAMES = ["全部", "图片", "视频", "文档", "音频", "压缩包", "其他"]

    // ---------- 传输页 ----------
    @Published var taskFilter = "all"
    @Published var taskSelMode = false
    @Published var taskSelected: [String] = []

    // ---------- 本地页 ----------
    @Published var localCur: URL = TaskManager.shared.downloadRoot()
    @Published var localItems: [URL] = []
    @Published var localShowPath: URL? = nil      // 搜索态显示相对路径
    @Published var localSelMode = false
    @Published var localSelected: [String] = []
    @Published var localSearchQuery = ""
    @Published var localSearchShown = false
    @Published var localClipFiles: [URL]? = nil
    @Published var localClipMove = false
    @Published var localEmptyText = "没有下载好的文件"
    @Published var localEmptyVisible = false
    @Published var localCrumbText: String? = nil   // 搜索态单段文字
    @Published var lastLocalReload: TimeInterval = 0

    var localRoot: URL { TaskManager.shared.downloadRoot() }

    // ---------- 我的页 ----------
    @Published var mineUser: String? = nil
    @Published var mineUserPhoto: String? = nil
    @Published var mineQuota: [Int64]? = nil
    @Published var mineAssets: [BaiduApi.Asset]? = nil
    @Published var mineAt: TimeInterval = 0
    @Published var mineLoading = false
    @Published var mineRiskCode: String = "—"
    @Published var mineRiskText: String = "—"
    @Published var couponStatusText: String = "—"
    @Published var couponStatusColor: UInt32 = 0xA2ABBD
    @Published var couponState: String = "idle"     // for sheet
    @Published var couponWant = false
    @Published var couponRemain: Int64 = 0
    @Published var couponErr: String? = nil
    @Published var couponStatusAt: TimeInterval = 0
    // 每日免费试用（我的页：pcs/adv leftover + callback 一键领取）
    @Published var trialStatusText: String = "—"
    @Published var trialStatusColor: UInt32 = 0xA2ABBD
    @Published var trialRemains: [Int] = []
    @Published var trialSheetOk = false
    var trialStatusAt: TimeInterval = 0
    @Published var lastRiskCheck: TimeInterval = 0
    @Published var loggedIn: Bool = !BaiduApi.cookie.isEmpty

    // 加速券（传输页底部条）
    @Published var boostTickets: [BaiduApi.Asset] = []
    @Published var boostNextName: String = ""
    @Published var boostNextDur: Int = 0
    @Published var boostNextCount: Int = 0
    var boostTicketsAt: TimeInterval = 0
    var boostBarCache = ""

    private var mineVisible = false
    static let MINE_TTL: TimeInterval = 60

    // 登录回调标记
    var onLoginChanged: (() -> Void)? = nil

    private init() {
        BaiduApi.cookie = Prefs.cookie
        currentPath = Prefs.lastDir
        loadMineCache()
        localCur = localRoot
    }

    // ---------- 轻提示 ----------
    func showToast(_ text: String) {
        DispatchQueue.main.async {
            self.toast = ToastInfo(text: text)
            let t = self.toast
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                if self.toast?.id == t?.id { self.toast = nil }
            }
        }
    }

    // =====================================================================
    // MARK: - 网盘页逻辑（对齐 MainActivity）
    // =====================================================================

    func switchTab(_ t: Int) {
        tab = t
        if t == 0 {
            applyView()
        } else if t == 1 {
            tasksBump()
            TaskManager.shared.bump()
            maybeRefreshBoostTickets()
        } else if t == 2 {
            loadLocal()
        } else if t == 3 {
            refreshMine()
        }
    }

    /// 1.2.44: 网盘 provider 切换（网盘页标题点一下）
    func askProviderSwitch() {
        alert = AlertKind(title: "切换网盘", message: "当前：" + (provider == "xunlei" ? "迅雷云盘" : "百度网盘"),
                          confirm: "百度网盘", cancel: "取消",
                          onConfirm: { self.setProvider("baidu") },
                          extra: "迅雷云盘", onExtra: { self.setProvider("xunlei") })
    }

    func setProvider(_ p: String) {
        provider = p
        Prefs.provider = p
        // 1.2.47: 传输页按 provider 分隔——切网盘时退出任务多选（选中集是随当前列表的）
        if taskSelMode { taskSelMode = false; taskSelected = [] }
        if p == "xunlei" {
            if XunleiApi.isLoggedIn && XunleiModel.shared.files.isEmpty && !XunleiModel.shared.loading {
                XunleiModel.shared.load()
            }
        } else {
            loadDir(currentPath)
        }
    }

    private func tasksBump() { objectWillChange.send() }

    // ---------- 载入目录 ----------

    func loadDir(_ path: String) {
        if loading { return }
        loading = true
        currentPath = path
        Prefs.lastDir = path
        if netSearchMode {
            netSearchMode = false
            netSearchKey = ""
            searchResults = []
        }
        if recentMode {
            recentMode = false
            recentList = []
        }
        if selMode { exitSelMode() }
        chromeCollapsed = false
        emptyText = "加载中…"
        emptyVisible = true
        DispatchQueue.global().async {
            do {
                let files = try BaiduApi.listDir(path)
                DispatchQueue.main.async {
                    self.loading = false
                    if self.currentPath == path {
                        self.currentFiles = files
                        self.applyView()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    self.currentFiles = []
                    self.applyView()
                    let msg = (error as? IOException)?.message ?? error.localizedDescription
                    // 1.2.43: 百度 /api/list 对不存在的目录返回 errno=-9（iPhone 17 用户报「我的网盘」加载失败 errno=-9）——
                    // 上次停留的目录被删/改名后一直卡 -9 → 自动回根目录重试
                    if msg.contains("errno=-9"), path != "/" {
                        self.currentPath = "/"
                        Prefs.lastDir = "/"
                        self.loadDir("/")
                        self.showToast("目录已不存在，已回到根目录")
                        return
                    }
                    self.emptyText = "加载失败：" + msg
                    self.emptyVisible = true
                }
            }
        }
    }

    func typeMatch(_ f: BFile) -> Bool {
        if typeFilter == "全部" { return true }
        if f.isDir { return false }
        let n = f.name.lowercased()
        let ext = n.contains(".") ? String(n[n.index(after: n.lastIndex(of: ".")!)...]) : ""
        switch typeFilter {
        case "图片": return ext.range(of: "^(jpg|jpeg|png|gif|bmp|webp|heic)$", options: .regularExpression) != nil
        case "视频": return ext.range(of: "^(mp4|mkv|avi|ts|mov|flv|wmv|m4v|rmvb|mpg|mpeg|webm)$", options: .regularExpression) != nil
        case "文档": return ext.range(of: "^(txt|md|pdf|doc|docx|xls|xlsx|ppt|pptx|csv|log|json|xml|epub|html|htm)$", options: .regularExpression) != nil
        case "音频": return ext.range(of: "^(mp3|flac|wav|aac|ogg|m4a|ape)$", options: .regularExpression) != nil
        case "压缩包": return ext.range(of: "^(zip|rar|7z|tar|gz|bz2|xz)$", options: .regularExpression) != nil
        case "其他": return ext.range(of: "^(jpg|jpeg|png|gif|bmp|webp|heic|mp4|mkv|avi|ts|mov|flv|wmv|m4v|rmvb|mpg|mpeg|webm|txt|md|pdf|doc|docx|xls|xlsx|ppt|pptx|csv|log|json|xml|epub|html|htm|mp3|flac|wav|aac|ogg|m4a|ape|zip|rar|7z|tar|gz|bz2|xz)$", options: .regularExpression) == nil
        default: return true
        }
    }

    func applyView() {
        if recentMode {
            viewFiles = recentList
            emptyVisible = recentList.isEmpty
            emptyText = "暂无最近文件"
            return
        }
        if netSearchMode {
            viewFiles = searchResults
            emptyVisible = searchResults.isEmpty
            emptyText = "没有匹配的文件"
            return
        }
        var list: [BFile] = []
        let q = searchQuery.trimmingCharacters(in: .whitespaces).lowercased()
        for f in currentFiles {
            if !q.isEmpty && !f.name.lowercased().contains(q) { continue }
            if !typeMatch(f) { continue }
            list.append(f)
        }
        let key = Prefs.sortKey
        let asc = Prefs.sortAsc
        list.sort { a, b in
            if a.isDir != b.isDir { return a.isDir }
            let c: Int
            if key == "name" { c = a.name.lowercased().compare(b.name.lowercased()).rawValue }
            else if key == "size" { c = a.size < b.size ? -1 : (a.size > b.size ? 1 : 0) }
            else { c = a.mtime < b.mtime ? -1 : (a.mtime > b.mtime ? 1 : 0) }
            return asc ? c < 0 : c > 0
        }
        viewFiles = list
        emptyVisible = list.isEmpty
        emptyText = currentFiles.isEmpty ? "空目录" : "没有匹配的文件"
    }

    // ---------- 最近文件 ----------

    func enterRecentMode() {
        if selMode { exitSelMode() }
        netSearchMode = false
        netSearchKey = ""
        searchResults = []
        recentMode = true
        recentList = []
        viewFiles = []
        emptyText = "加载中…"
        emptyVisible = true
        DispatchQueue.global().async {
            do {
                let res = try BaiduApi.recentFiles()
                DispatchQueue.main.async {
                    if !self.recentMode { return }
                    self.recentList = res
                    self.applyView()
                }
            } catch {
                DispatchQueue.main.async {
                    if !self.recentMode { return }
                    self.emptyText = "加载失败：" + ((error as? IOException)?.message ?? error.localizedDescription)
                    self.emptyVisible = true
                }
            }
        }
    }

    func exitRecentMode() {
        recentMode = false
        recentList = []
        loadDir(currentPath)
    }

    // ---------- 全盘搜索 ----------

    func runNetSearch(_ key: String) {
        netSearchKey = key
        if tab == 0 {
            emptyText = "全盘搜索中…"
            emptyVisible = true
        }
        DispatchQueue.global().async {
            do {
                let res = try BaiduApi.searchAll(key)
                DispatchQueue.main.async {
                    if self.netSearchKey != key { return }
                    if self.selMode { self.exitSelMode() }
                    self.searchQuery = ""
                    self.netSearchMode = true
                    self.searchResults = res
                    self.applyView()
                }
            } catch {
                self.showToast("搜索失败：" + ((error as? IOException)?.message ?? error.localizedDescription))
            }
        }
    }

    func exitNetSearch() {
        netSearchMode = false
        netSearchKey = ""
        searchResults = []
        searchQuery = ""
        loadDir(currentPath)
    }

    func refreshAfterMutation() {
        if netSearchMode { runNetSearch(netSearchKey) }
        else if recentMode { enterRecentMode() }
        else { loadDir(currentPath) }
    }

    // ---------- 选择 ----------

    func enterSelMode(_ f: BFile? = nil) {
        if tab != 0 || selMode { return }
        selMode = true
        selectedPaths = []
        if let f = f { selectedPaths = [f.path] }
    }

    func exitSelMode() {
        selMode = false
        selectedPaths = []
        applyView()
    }

    func toggleSelected(_ path: String) {
        if let i = selectedPaths.firstIndex(of: path) { selectedPaths.remove(at: i) }
        else { selectedPaths.append(path) }
        // 取消勾选到空 → 退出多选（底部操作面板消失）
        if selMode && selectedPaths.isEmpty { exitSelMode() }
    }

    func selectAllFiles() {
        selectedPaths = viewFiles.map { $0.path }
    }

    func findFileByPath(_ p: String) -> BFile? {
        if let f = currentFiles.first(where: { $0.path == p }) { return f }
        if let f = searchResults.first(where: { $0.path == p }) { return f }
        if let f = recentList.first(where: { $0.path == p }) { return f }
        return nil
    }

    func selectedBFiles() -> [BFile] {
        selectedPaths.compactMap { findFileByPath($0) }
    }

    // ---------- 文件操作 ----------

    func confirmDeleteNet(_ items: [BFile]) {
        var msg: String
        if items.count == 1 {
            let f0 = items[0]
            msg = "确定删除「\(f0.name)」？" + (f0.isDir ? "\n（文件夹会连同其中的全部内容一起删除）" : "")
        } else {
            msg = "确定删除选中的 \(items.count) 项？"
        }
        msg += "\n删除后可在百度网盘网页版「回收站」找回。"
        alert = AlertKind(title: "删除网盘文件", message: msg, confirm: "删除", cancel: "取消", onConfirm: { [weak self] in
            guard let self = self else { return }
            let ps = items.map { $0.path }
            self.showToast("正在删除…")
            DispatchQueue.global().async {
                do {
                    try BaiduApi.deleteFiles(ps)
                    self.removeRecentPaths(ps)
                    DispatchQueue.main.async {
                        self.showToast("已删除 \(items.count) 项")
                        self.refreshAfterMutation()
                    }
                } catch {
                    self.showToast("删除失败：" + ((error as? IOException)?.message ?? error.localizedDescription))
                }
            }
        })
    }

    func removeRecentPaths(_ paths: [String]) {
        if let data = Prefs.recentFiles.data(using: .utf8),
           let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            let filtered = arr.filter { !paths.contains(($0["path"] as? String) ?? "") }
            if let d = try? JSONSerialization.data(withJSONObject: filtered),
               let s = String(data: d, encoding: .utf8) { Prefs.recentFiles = s }
        }
    }

    func renameNetFile(_ f: BFile) {
        alert = AlertKind(title: "重命名", message: nil, input: f.name, confirm: "确定", cancel: "取消", onConfirmInput: { [weak self] nn in
            guard let self = self else { return }
            let name = nn.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains("/") { self.showToast("名称无效"); return }
            if name == f.name { return }
            self.showToast("正在重命名…")
            DispatchQueue.global().async {
                do {
                    try BaiduApi.renameFile(f.fsId, f.path, name)
                    DispatchQueue.main.async {
                        self.showToast("已重命名为「\(name)」")
                        self.refreshAfterMutation()
                    }
                } catch {
                    self.showToast("重命名失败：" + ((error as? IOException)?.message ?? error.localizedDescription))
                }
            }
        })
    }

    func newNetFolder() {
        alert = AlertKind(title: "新建文件夹（\(currentPath)）", message: nil, input: "", placeholder: "文件夹名", confirm: "创建", cancel: "取消", onConfirmInput: { [weak self] nn in
            guard let self = self else { return }
            let name = nn.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains("/") { self.showToast("名称无效"); return }
            let p = (self.currentPath == "/" ? "/" : self.currentPath + "/") + name
            self.showToast("正在创建…")
            DispatchQueue.global().async {
                do {
                    try BaiduApi.mkdir(p)
                    DispatchQueue.main.async {
                        self.showToast("已创建文件夹「\(name)」")
                        self.refreshAfterMutation()
                    }
                } catch {
                    self.showToast("创建失败：" + ((error as? IOException)?.message ?? error.localizedDescription))
                }
            }
        })
    }

    func askGlobalSearch() {
        alert = AlertKind(title: "全盘搜索（整个网盘）", message: nil, input: "", placeholder: "文件名关键词", confirm: "搜索", cancel: "取消", onConfirmInput: { [weak self] q in
            let kw = q.trimmingCharacters(in: .whitespaces)
            if !kw.isEmpty { self?.runNetSearch(kw) }
        })
    }

    func doTransfer(_ opera: String, _ items: [BFile], _ destDir: String) {
        let move = opera == "move"
        if move {
            let same = items.allSatisfy { BaiduApi.dirOf($0.path) == destDir }
            if same { showToast("所选项目已在目标目录"); return }
        }
        showToast(move ? "正在移动…" : "正在复制…")
        DispatchQueue.global().async {
            do {
                try BaiduApi.transferFiles(opera, items, destDir)
                DispatchQueue.main.async {
                    self.showToast("已" + (move ? "移动" : "复制") + " \(items.count) 项到 \(destDir)")
                    self.refreshAfterMutation()
                }
            } catch {
                self.showToast((move ? "移动失败：" : "复制失败：") + ((error as? IOException)?.message ?? error.localizedDescription))
            }
        }
    }

    func shareNetFiles(_ items: [BFile]) {
        let ids = items.map { $0.fsId }
        showToast("正在创建分享链接…")
        DispatchQueue.global().async {
            do {
                let link = try BaiduApi.shareFiles(ids)
                DispatchQueue.main.async {
                    self.alert = AlertKind(title: "分享链接", message: link + "\n\n（公开分享，无提取码）", confirm: "复制链接", cancel: "关闭", onConfirm: {
                        UIPasteboard.general.string = link
                        self.showToast("已复制到剪贴板")
                    })
                }
            } catch {
                self.showToast((error as? IOException)?.message ?? "分享失败")
            }
        }
    }

    func showNetProps(_ f: BFile) {
        func text(_ md5: String?) -> String {
            var sb = "名称：\(f.name)\n路径：\(f.path)\n类型：\(f.isDir ? "文件夹" : "文件")\n"
            if !f.isDir { sb += "大小：\(Fmt.humanSize(f.size))（\(f.size) 字节）\n" }
            sb += "修改时间：\(Fmt.dateTimeSec(f.mtime))\nfs_id：\(f.fsId)"
            if !f.isDir { sb += "\nMD5：" + (md5 == nil ? "读取中…" : (md5!.isEmpty ? "（无）" : md5!)) }
            return sb
        }
        alert = AlertKind(title: "属性", message: text(nil), confirm: "好", cancel: nil, onConfirm: nil)
        if !f.isDir {
            DispatchQueue.global().async {
                let md5 = (try? BaiduApi.fileMd5(f.fsId)) ?? ""
                DispatchQueue.main.async {
                    // 如果还在展示属性弹窗则更新
                    if self.alert?.title == "属性" {
                        self.alert = AlertKind(title: "属性", message: text(md5), confirm: "好", cancel: nil, onConfirm: nil)
                    }
                }
            }
        }
    }

    // ---------- 下载/播放入口 ----------

    /// 1.2.24: 下载前查本地下载目录是否已有同名文件
    func localDupExists(_ name: String) -> Bool {
        let p = TaskManager.shared.downloadDir().appendingPathComponent(TaskManager.safeName(name)).path
        return FileManager.default.fileExists(atPath: p)
    }

    /// 1.2.24: 「文件本地已存在」弹窗（解压弹窗同款白卡）：取消 / 重新下载 / 跳转本地
    func confirmLocalDup(_ name: String, onProceed: @escaping () -> Void) {
        alert = AlertKind(title: "文件本地已存在",
                          message: "「\(name)」已存在于本地下载目录。\n是否重新下载，还是跳转到本地文件？",
                          confirm: "重新下载", cancel: "取消",
                          onConfirm: onProceed,
                          extra: "跳转本地",
                          onExtra: {
            let m = AppModel.shared
            m.localSearchShown = false
            m.localSearchQuery = ""
            m.localCur = TaskManager.shared.downloadDir()
            m.switchTab(2)
        })
    }

    func enqueueDownload(_ f: BFile) {
        if BaiduApi.cookie.isEmpty {
            showToast("请先设置 Cookie")
            sheet = .settings
            return
        }
        if localDupExists(f.name) {   // 1.2.24: 本地已存在 → 弹窗询问
            confirmLocalDup(f.name) { self.enqueueDownloadNow(f) }
            return
        }
        enqueueDownloadNow(f)
    }

    private func enqueueDownloadNow(_ f: BFile) {
        TaskManager.shared.add(f.path, f.name, f.size, f.fsId)
        showToast("已加入下载队列：" + f.name)
        switchTab(1)
    }

    func doBatchDownload(_ paths: [String]) {
        if BaiduApi.cookie.isEmpty {
            showToast("请先设置 Cookie")
            sheet = .settings
            return
        }
        var files: [BFile] = []
        var dirs: [String] = []
        for p in paths {
            if let f = findFileByPath(p) {
                if f.isDir { dirs.append(f.path) } else { files.append(f) }
            }
        }
        // 1.2.24: 本地已存在 → 弹窗（取消 / 重新下载 / 跳转本地）
        if let dup = files.first(where: { localDupExists($0.name) }) {
            exitSelMode()
            confirmLocalDup(dup.name) { self.doBatchDownloadNow(files, dirs) }
            return
        }
        exitSelMode()
        doBatchDownloadNow(files, dirs)
    }

    private func doBatchDownloadNow(_ files: [BFile], _ dirs: [String]) {
        let tm = TaskManager.shared
        for f in files { _ = tm.add(f.path, f.name, f.size, f.fsId) }
        if !files.isEmpty {
            showToast("已加入 \(files.count) 个文件")
        }
        if !dirs.isEmpty {
            if scanning {
                showToast("已有文件夹在扫描中，请稍候")
            } else {
                scanning = true
                showToast("正在扫描 \(dirs.count) 个文件夹…")
                DispatchQueue.global().async { self.scanDirsAndEnqueue(dirs) }
            }
        }
        switchTab(1)
    }

    private func scanDirsAndEnqueue(_ roots: [String]) {
        let tm = TaskManager.shared
        var stack: [String] = roots.reversed()
        var totalFiles = 0
        while !stack.isEmpty {
            while tm.isBusy() { Thread.sleep(forTimeInterval: 1.0) }
            let d = stack.removeLast()
            do {
                let ls = try BaiduApi.listDir(d)
                for f in ls.reversed() {
                    if f.isDir { stack.append(f.path) }
                    else { _ = tm.add(f.path, f.name, f.size, f.fsId); totalFiles += 1 }
                }
            } catch {
                let msg = (error as? IOException)?.message ?? error.localizedDescription
                self.showToast("扫描失败：" + msg)
            }
        }
        scanning = false
        if totalFiles > 0 {
            showToast("文件夹扫描完成，已加入 \(totalFiles) 个文件")
        } else {
            showToast("所选文件夹为空")
        }
    }

    // 文件点击：视频 → 选择卡；其它 → 下载
    func onFileClick(_ f: BFile) {
        if BaiduApi.isVideoName(f.name) {
            sheet = .playChoose(f)
        } else {
            // 与安卓一致：点行不直接下载 → 进入选择并选中（等同一个圈），底部操作栏点「下载」才下
            enterSelMode(f)
        }
    }

    /// 网盘在线播放（多媒体通道 dlna 原画质）
    func playNetVideo(_ f: BFile) {
        if BaiduApi.cookie.isEmpty {
            showToast("请先设置 Cookie")
            sheet = .settings
            return
        }
        var vids: [BFile] = []
        for x in currentFiles where !x.isDir && BaiduApi.isVideoName(x.name) { vids.append(x) }
        vids.sort { $0.name.lowercased() < $1.name.lowercased() }
        var pl: [String] = []
        var idx = 0
        for x in vids {
            pl.append(x.path)
            if x.path == f.path { idx = pl.count - 1 }
        }
        if !pl.contains(f.path) {
            pl = [f.path]
            idx = 0
        }
        playerRoute = PlayerRoute(spec: PlayerSpec(netMode: true, netPath: f.path, title: f.name, playlist: pl, index: idx))
    }

    /// 本地文件播放（带同目录 playlist）
    func playLocalFile(_ f: URL) {
        var pl: [String] = []
        var idx = 0
        let dir = f.deletingLastPathComponent()
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let vids = files.filter { BaiduApi.isVideoName($0.lastPathComponent) }
                .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
            for v in vids {
                pl.append(v.path)
                if v.path == f.path { idx = pl.count - 1 }
            }
        }
        if pl.isEmpty { pl = [f.path]; idx = 0 }
        playerRoute = PlayerRoute(spec: PlayerSpec(netMode: false, path: f.path, title: f.lastPathComponent, playlist: pl, index: idx))
    }

    // =====================================================================
    // MARK: - 我的页
    // =====================================================================

    func loadMineCache() {
        let s = Prefs.mineCache
        if s.isEmpty { return }
        guard let data = s.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let ck = BaiduApi.md5Hex(BaiduApi.cookie.isEmpty ? "" : BaiduApi.cookie)
        if (o["ck"] as? String ?? "") != ck { return }
        mineUser = (o["user"] as? String) ?? ""
        let ph = (o["photo"] as? String) ?? ""
        mineUserPhoto = ph.isEmpty ? nil : ph
        if let used = o["used"] as? NSNumber, let total = o["total"] as? NSNumber {
            mineQuota = [used.int64Value, total.int64Value]
        }
        if let arr = o["assets"] as? [[String: Any]] {
            mineAssets = arr.map { x in
                BaiduApi.Asset(name: (x["n"] as? String) ?? "",
                               count: (x["c"] as? NSNumber)?.intValue ?? 0,
                               expireEnd: (x["e"] as? NSNumber)?.int64Value ?? 0,
                               status: (x["s"] as? String) ?? "")
            }
        }
        mineAt = (o["at"] as? NSNumber)?.doubleValue ?? 0
    }

    func saveMineCache() {
        var o: [String: Any] = [:]
        o["ck"] = BaiduApi.md5Hex(BaiduApi.cookie.isEmpty ? "" : BaiduApi.cookie)
        o["user"] = mineUser ?? ""
        o["photo"] = mineUserPhoto ?? ""
        if let q = mineQuota { o["used"] = q[0]; o["total"] = q[1] }
        if let assets = mineAssets {
            o["assets"] = assets.map { ["n": $0.name, "c": $0.count, "e": $0.expireEnd, "s": $0.status] as [String: Any] }
        }
        o["at"] = mineAt
        if let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) {
            Prefs.mineCache = s
        }
    }

    func clearMineCache() {
        mineUser = nil
        mineUserPhoto = nil
        mineQuota = nil
        mineAssets = nil
        mineAt = 0
        mineLoading = false
        Prefs.mineCache = ""
    }

    func refreshMine() {
        loggedIn = !BaiduApi.cookie.isEmpty
        if !loggedIn {
            mineRiskCode = "—"; mineRiskText = "未登录"
            return
        }
        // 账号状态 15s 节流
        if Date().timeIntervalSince1970 - lastRiskCheck > 15 { checkAccountAsync(false) }
        ensureCouponBound()
        maybeRefreshCouponStatus()
        maybeRefreshTrialStatus()
        if mineLoading || Date().timeIntervalSince1970 - mineAt < AppModel.MINE_TTL { return }
        mineLoading = true
        DispatchQueue.global().async {
            var any = false
            var name: String? = nil
            var photo: String? = nil
            let prof = BaiduApi.getUserProfile()
            let n = prof.name
            if !n.isEmpty { name = n; any = true }
            if !prof.photo.isEmpty { photo = prof.photo }
            var q: [Int64]? = nil
            do { q = try BaiduApi.getQuota(); any = true } catch { }
            var assets: [BaiduApi.Asset]? = nil
            do { assets = try BaiduApi.getAssets(); any = true } catch { }
            DispatchQueue.main.async {
                self.mineLoading = false
                if let name = name, !name.isEmpty { self.mineUser = name }
                if let photo = photo { self.mineUserPhoto = photo }
                if let q = q { self.mineQuota = q }
                if let a = assets { self.mineAssets = a }
                if any { self.mineAt = Date().timeIntervalSince1970 }
                self.saveMineCache()
                if let a = assets { self.syncBoostTicketsFromAssets(a) }
            }
        }
    }

    /// 有效（未使用未过期）资产
    func validAssets(_ assets: [BaiduApi.Asset]?) -> [BaiduApi.Asset] {
        guard let assets = assets else { return [] }
        let now = Int64(Date().timeIntervalSince1970)
        return assets.filter { a in
            if a.count <= 0 { return false }
            if a.expireEnd > 0 && a.expireEnd < now { return false }
            if !a.status.isEmpty && a.status != "2" { return false }
            return true
        }
    }

    func syncBoostTicketsFromAssets(_ assets: [BaiduApi.Asset]) {
        boostTickets = validAssets(assets).filter { $0.name.contains("极速下载券") }
        boostTicketsAt = Date().timeIntervalSince1970
        boostBarCache = ""
    }

    static func ticketDurationMs(_ name: String) -> Int64 {
        let re = try! NSRegularExpression(pattern: "[（(]\\s*(\\d+)\\s*(秒|分钟|分)\\s*[）)]")
        let ns = name as NSString
        if let m = re.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) {
            let n = Int64(ns.substring(with: m.range(at: 1))) ?? 1
            let unit = ns.substring(with: m.range(at: 2))
            return unit.hasPrefix("秒") ? n * 1000 : n * 60000
        }
        return 60_000
    }

    func useSpeedTicket(_ name: String) {
        if !hasActiveTasks() {
            alert = AlertKind(title: "请先开始下载",
                              message: "当前没有进行中的下载任务。\n加速券请在下载进行中使用，避免时间空转浪费。",
                              confirm: "好", cancel: nil, onConfirm: nil)
            return
        }
        alert = AlertKind(title: "使用" + name,
                          message: "确定使用「\(name)」？\n使用后立即开启极速下载提速，传输页会显示剩余时间。",
                          confirm: "使用", cancel: "取消", onConfirm: { [weak self] in
            self?.doConsumeSpeedTicket(name)
        })
    }

    /// 是否已有进行中的下载任务（用券加速前置条件：只在下载时可用，避免窗口空转浪费）
    func hasActiveTasks() -> Bool {
        TaskManager.shared.list().contains {
            $0.status == BFTask.QUEUED || $0.status == BFTask.PREPARING || $0.status == BFTask.DOWNLOADING
        }
    }

    /// 使用加速券（已确认后调用）：官方 priviledge 链 querydownload → consume(type=source_type) → boostUntil
    func doConsumeSpeedTicket(_ name: String) {
        DispatchQueue.global().async {
            do {
                // （freqctrl consume 只认游戏券额度，对广告试用券 200 但不扣券也不开窗）
                guard let p = try BaiduApi.queryDownloadPrivilege() else { throw IOException("没有可用的加速特权") }
                let durSec = try BaiduApi.consumePrivilege(p.1, p.2)
                let durMs: Int64 = durSec > 0 ? Int64(durSec) * 1000 : AppModel.ticketDurationMs(name)
                DispatchQueue.main.async {
                    Prefs.boostUntil = Int64(Date().timeIntervalSince1970 * 1000) + durMs
                    self.boostBarCache = ""
                    self.showToast("已使用「\(name)」，提速已开启")
                    TaskManager.shared.boostRefresh()   // 清直链缓存 + 当前任务重取链（csl=80 → csl=0）
                    DispatchQueue.global().async {
                        if let a2 = try? BaiduApi.getAssets() {
                            DispatchQueue.main.async {
                                self.mineAssets = a2
                                self.mineAt = Date().timeIntervalSince1970
                                self.saveMineCache()
                                self.syncBoostTicketsFromAssets(a2)
                            }
                        }
                    }
                }
            } catch {
                self.showToast((error as? IOException)?.message ?? "使用失败")
            }
        }
    }

    // ---------- 账号状态 ----------

    func checkAccountAsync(_ showOk: Bool) {
        if BaiduApi.cookie.isEmpty { return }
        lastRiskCheck = Date().timeIntervalSince1970
        if mineRiskText.isEmpty || mineRiskText == "—" || mineRiskText == "未登录" {
            mineRiskText = "检查中…"
            mineRiskCode = "checking"
        }
        DispatchQueue.global().async {
            let (code, msg) = BaiduApi.checkAccount()
            DispatchQueue.main.async {
                self.mineRiskCode = code
                switch code {
                case "ok": self.mineRiskText = "账号正常"
                case "limited": self.mineRiskText = "限频中"
                case "invalid": self.mineRiskText = "Cookie 已失效"
                case "banned": self.mineRiskText = "黑名单"
                default: self.mineRiskText = "检查失败"
                }
                // 1.2.30: 服务器判 Cookie 失效(errno -6) → 清「我的页」秒显缓存。
                // mineCache 只按 cookie 字符串指纹校验（字符串没变但服务器端失效时不会自动清）
                // → 否则还显示着上次登录的用户名/空间/资产（假登录态）。
                if code == "invalid" { self.clearMineCache() }
                if code == "ok" {
                    if showOk { self.showToast("账号正常") }
                } else {
                    self.showToast(msg)
                }
            }
        }
    }

    // ---------- 云端领券（szcloud-hub） ----------

    func maybeRefreshCouponStatus() {
        if Date().timeIntervalSince1970 - couponStatusAt < 60 { return }
        couponStatusAt = Date().timeIntervalSince1970
        DispatchQueue.global().async {
            if let j = UpdateManager.jsonGet(UpdateManager.HUB_BASE + "/status") {
                self.applyCouponStatus(j)
            }
        }
    }

    private func applyCouponStatus(_ j: [String: Any]) {
        let state = (j["state"] as? String) ?? "idle"
        let remain = (j["remainingTaskTime"] as? NSNumber)?.int64Value ?? 0
        let want = (j["want"] as? NSNumber)?.boolValue ?? false
        DispatchQueue.main.async {
            if state == "done" {
                self.couponStatusText = "今日已领"
                self.couponStatusColor = 0x00A88F
            } else if want {
                let min = max(1, (remain + 59) / 60)
                self.couponStatusText = "领取中 · 剩 \(min) 分"
                self.couponStatusColor = 0x2689FF
            } else {
                self.couponStatusText = "未领取"
                self.couponStatusColor = 0xA2ABBD
            }
        }
    }

    func showCouponDialog() {
        DispatchQueue.global().async {
            var state = "idle"
            var want = false
            var remain: Int64 = 0
            var err: String? = nil
            if let j = UpdateManager.jsonGet(UpdateManager.HUB_BASE + "/status") {
                state = (j["state"] as? String) ?? "idle"
                want = (j["want"] as? NSNumber)?.boolValue ?? false
                remain = (j["remainingTaskTime"] as? NSNumber)?.int64Value ?? 0
                self.applyCouponStatus(j)
            } else {
                err = "查询失败"
            }
            DispatchQueue.main.async {
                self.couponState = state
                self.couponWant = want
                self.couponRemain = remain
                self.couponErr = err
                self.sheet = .coupon
            }
        }
    }

    func couponAction(_ path: String, _ okMsg: String) {
        DispatchQueue.global().async {
            do {
                _ = try UpdateManager.httpPost(UpdateManager.HUB_BASE + path + "?k=" + UpdateManager.COUPON_BIND_KEY, "{}")
                DispatchQueue.main.async {
                    self.showToast(okMsg)
                    self.couponStatusAt = 0
                    self.maybeRefreshCouponStatus()
                }
            } catch {
                self.showToast("操作失败：" + error.localizedDescription)
            }
        }
    }

    /// 云端挂机跟账号走：BDUSS 变了就 /coupon/bind
    func ensureCouponBound() {
        let bduss = BaiduSign.cookieVal(BaiduApi.cookie, "BDUSS")
        if bduss.isEmpty { return }
        let h = BaiduApi.md5Hex(bduss)
        if h == Prefs.couponSync { return }
        DispatchQueue.global().async {
            do {
                let body = "{\"bduss\":\"\(bduss)\"}"
                _ = try UpdateManager.httpPost(UpdateManager.HUB_BASE + "/coupon/bind?k=" + UpdateManager.COUPON_BIND_KEY, body)
                Prefs.couponSync = h
                self.couponStatusAt = 0
                self.maybeRefreshCouponStatus()
            } catch { }
        }
    }

    // ---------- 每日免费试用（pcs/adv leftover + callback 一键领取） ----------

    func maybeRefreshTrialStatus() {
        if BaiduApi.cookie.isEmpty { return }
        if Date().timeIntervalSince1970 - trialStatusAt < 60 { return }
        trialStatusAt = Date().timeIntervalSince1970
        DispatchQueue.global().async {
            var total = 0
            var ok = false
            for sid in BaiduApi.TRIAL_SIDS {
                if let r = try? BaiduApi.advLeftover(sid) { total += r.0; ok = true }
                Thread.sleep(forTimeInterval: 0.35)
            }
            if !ok { self.trialStatusAt = 0; return }
            DispatchQueue.main.async {
                self.trialStatusText = total > 0 ? "可领 \(total) 次" : "今日已领完"
                self.trialStatusColor = total > 0 ? 0x2689FF : 0x00A88F
            }
        }
    }

    func showTrialDialog() {
        DispatchQueue.global().async {
            var remains = [Int](repeating: -1, count: BaiduApi.TRIAL_SIDS.count)
            var ok = false
            for (k, sid) in BaiduApi.TRIAL_SIDS.enumerated() {
                if let r = try? BaiduApi.advLeftover(sid) { remains[k] = r.0; ok = true }
                Thread.sleep(forTimeInterval: 0.35)
            }
            DispatchQueue.main.async {
                self.trialRemains = remains
                self.trialSheetOk = ok
                self.sheet = .trial
            }
        }
    }

    func claimDailyTrials(_ remains: [Int]) {
        DispatchQueue.global().async {
            var got = 0
            for (k, sid) in BaiduApi.TRIAL_SIDS.enumerated() {
                let n = (k < remains.count && remains[k] > 0) ? remains[k] : 0
                var j = 0
                while j < n {
                    let ec = (try? BaiduApi.advCallback(sid)) ?? -1
                    if ec != 0 { break }
                    got += 1
                    j += 1
                    Thread.sleep(forTimeInterval: 0.4)
                }
            }
            var assets: [BaiduApi.Asset]? = nil
            if got > 0 { assets = try? BaiduApi.getAssets() }
            DispatchQueue.main.async {
                self.sheet = nil
                if got > 0 {
                    self.showToast("已领取 \(got) 次试用，已放入「我的资产」")
                    if let a = assets {
                        self.mineAssets = a
                        self.mineAt = Date().timeIntervalSince1970
                        self.saveMineCache()
                        self.syncBoostTicketsFromAssets(a)
                    }
                    self.trialStatusAt = 0
                    self.maybeRefreshTrialStatus()
                } else {
                    self.showToast("没有可领取的试用（可能今日已领完）")
                }
            }
        }
    }

    // ---------- 分享链接（剪贴板检测 → 分享页 → 转存到 /来自分享 并下载；1.2.21） ----------

    @Published var shareVisible = false
    @Published var shareTitleDir: String = ""
    @Published var shareFiles: [BaiduApi.ShareFile] = []
    @Published var sharePicked: [Int64: BaiduApi.ShareFile] = [:]
    @Published var shareBusy: Bool = false
    @Published var sharePrompt = false
    @Published var sharePromptLink: String = ""
    @Published var sharePromptPwd: String = ""
    @Published var shareUserName: String = ""
    @Published var shareAvatar: String = ""
    private var shareCtx: (surlNo1: String, shareid: String, uk: String, randsk: String)? = nil
    private var lastShareClip: String = ""

    /// 从文本解析分享短码（含前导1）与提取码
    static func parseShareLink(_ text: String) -> (surl: String, pwd: String)? {
        let ns = text as NSString
        guard let re = try? NSRegularExpression(pattern: "pan\\.baidu\\.com/s/([A-Za-z0-9_\\-]+)"),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let surl = ns.substring(with: m.range(at: 1))
        var pwd = ""
        if let p = try? NSRegularExpression(pattern: "[?&]pwd=([A-Za-z0-9]{4})"),
           let pm = p.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            pwd = ns.substring(with: pm.range(at: 1))
        }
        if pwd.isEmpty, let p2 = try? NSRegularExpression(pattern: "(?:提取码|密码|访问码)\\s*[:：]?\\s*([A-Za-z0-9]{4})"),
           let pm2 = p2.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            pwd = ns.substring(with: pm2.range(at: 1))
        }
        return (surl, pwd)
    }

    /// 回前台读剪贴板：发现百度分享链接 → 底部卡片弹层（iOS 首次会弹系统「允许粘贴」）
    func checkClipboardShare() {
        shareDiag("check entered cookie=\(!BaiduApi.cookie.isEmpty)")
        if BaiduApi.cookie.isEmpty { return }
        let pb = UIPasteboard.general
        guard pb.hasStrings else { shareDiag("no strings"); return }
        guard let text = pb.string, !text.isEmpty, text.count <= 500 else { shareDiag("string nil/empty"); return }
        shareDiag("text=\(text.prefix(50))")
        if text == lastShareClip { return }
        // 1.2.44: 迅雷分享链接/口令 → 直接开迅雷分享页（pan.xunlei.com/s/… 或 #x…#）；magnet: 直接加磁力任务
        if !text.contains("pan.baidu.com/s/") {
            if text.lowercased().hasPrefix("magnet:") {
                lastShareClip = text
                XunleiManager.shared.addMagnet(text)
                showToast("已添加磁力下载")
                return
            }
            if XunleiModel.looksLikeXunleiShare(text) {
                lastShareClip = text
                XunleiModel.shared.openShareText(text)
            }
            return
        }
        guard let sp = AppModel.parseShareLink(text) else { return }
        lastShareClip = text
        DispatchQueue.main.async {
            self.sharePromptLink = sp.surl
            self.sharePromptPwd = sp.pwd
            self.sharePrompt = true
        }
    }

    private func shareDiag(_ s: String) {
        let url = TaskManager.shared.downloadRoot().appendingPathComponent("share_diag.log")
        let line = "\(Int(Date().timeIntervalSince1970)) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func openShare(_ surlFull: String, _ pwd: String) {
        DispatchQueue.global().async {
            do {
                let (shareid, uk, errno) = try BaiduApi.shareInfo(surlFull)
                if shareid.isEmpty {
                    DispatchQueue.main.async { self.showToast("分享不存在 (errno \(errno))") }
                    return
                }
                let surlNo1 = surlFull.hasPrefix("1") ? String(surlFull.dropFirst()) : surlFull
                var randsk = ""
                if errno == -9 {
                    if pwd.isEmpty {
                        DispatchQueue.main.async { self.askSharePwd(surlFull, "该分享需要提取码") }
                        return
                    }
                    randsk = try BaiduApi.shareVerify(surlNo1, pwd)
                }
                let files = try BaiduApi.shareList(surlNo1, randsk, "")
                let (uname, avatar) = BaiduApi.shareUserInfo(uk)
                DispatchQueue.main.async {
                    self.shareCtx = (surlNo1, shareid, uk, randsk)
                    self.shareTitleDir = ""
                    self.shareFiles = files
                    self.shareUserName = uname
                    self.shareAvatar = avatar
                    self.shareVisible = true
                }
            } catch {
                let msg = (error as? IOException)?.message ?? "\(error)"
                DispatchQueue.main.async {
                    if msg.contains("提取码") { self.askSharePwd(surlFull, msg) }
                    else { self.showToast("打开分享失败：" + msg) }
                }
            }
        }
    }

    private func askSharePwd(_ surlFull: String, _ hint: String) {
        alert = AlertKind(title: "输入提取码", message: hint, input: "", placeholder: "提取码",
                          confirm: "确定", cancel: "取消", onConfirm: nil,
                          onConfirmInput: { [weak self] t in
            self?.openShare(surlFull, t.trimmingCharacters(in: .whitespaces))
        })
    }

    func shareNavigate(_ dir: String) {
        guard let ctx = shareCtx else { return }
        shareBusy = true
        DispatchQueue.global().async {
            do {
                let files = try BaiduApi.shareList(ctx.surlNo1, ctx.randsk, dir)
                DispatchQueue.main.async {
                    self.shareBusy = false
                    self.shareTitleDir = dir
                    self.shareFiles = files
                }
            } catch {
                DispatchQueue.main.async { self.shareBusy = false; self.showToast("列表失败") }
            }
        }
    }

    /// 转存到 /来自分享。alsoDownload=false → 只保存（官方「保存」）；true → 转存后加入下载队列（官方「下载」）
    func shareTransferAndDownload(alsoDownload: Bool = false) {
        guard let ctx = shareCtx else { return }
        let picked = Array(sharePicked.values)
        if picked.isEmpty { return }
        shareBusy = true
        let ids = "[" + picked.map { String($0.fsId) }.joined(separator: ",") + "]"
        DispatchQueue.global().async {
            do {
                BaiduApi.ensureDir("/来自分享")
                let decoded = ctx.randsk.removingPercentEncoding ?? ctx.randsk
                let extra = try BaiduApi.shareTransfer(ctx.shareid, ctx.uk, decoded, ids, "/来自分享")
                if alsoDownload {
                    var byId: [Int64: BaiduApi.ShareFile] = [:]
                    for f in picked { byId[f.fsId] = f }
                    var added = 0
                    let tm = TaskManager.shared
                    for o in extra {
                        let to = (o["to"] as? String) ?? ""
                        let toId = (o["to_fs_id"] as? NSNumber)?.int64Value ?? 0
                        let fromId = (o["from_fs_id"] as? NSNumber)?.int64Value ?? 0
                        if to.isEmpty || toId == 0 { continue }
                        let nm = (to as NSString).lastPathComponent
                        let size = byId[fromId]?.size ?? 0
                        _ = tm.add(to, nm, size, toId)
                        added += 1
                    }
                    let fadded = added
                    DispatchQueue.main.async {
                        self.shareBusy = false
                        self.shareVisible = false
                        self.sharePicked = [:]
                        self.showToast("已转存 \(fadded) 项并加入下载队列")
                        self.switchTab(1)
                    }
                } else {
                    let fadded = extra.count
                    DispatchQueue.main.async {
                        self.shareBusy = false
                        self.shareVisible = false
                        self.sharePicked = [:]
                        self.showToast("已保存 \(fadded) 项到「/来自分享」")
                        self.loadDir("/来自分享")
                        self.switchTab(0)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.shareBusy = false
                    self.showToast("转存失败：" + ((error as? IOException)?.message ?? "\(error)"))
                }
            }
        }
    }

    // ---------- 加速条（传输页） ----------

    /// 传输页「用券加速」→ 查下一张加速特权（querydownload 按过期顺序出队）→ 底部弹层。
    /// ⚠ 不能按名字选券：服务器只按过期顺序给 next_priviledge（选 30 秒可能实际扣 5 秒券）——弹层显示服务端返回的。
    func showBoostDialog() {
        DispatchQueue.global().async {
            do {
                if let p = try BaiduApi.queryDownloadPrivilege() {
                    let dur = p.3
                    let nm = dur >= 60 ? "极速下载券（\(dur / 60)分钟）" : "极速下载券（\(dur)秒）"
                    DispatchQueue.main.async {
                        self.boostNextName = nm
                        self.boostNextDur = dur
                        self.boostNextCount = p.0
                        self.sheet = .boostPicker
                    }
                } else {
                    DispatchQueue.main.async { self.showToast("没有可用的加速特权") }
                }
            } catch {
                self.showToast("查询失败")
            }
        }
    }

    func maybeRefreshBoostTickets() {
        if BaiduApi.cookie.isEmpty { return }
        if Date().timeIntervalSince1970 - boostTicketsAt < 30 { return }
        // 1.2.31: 发起即记时。之前只在成功回调里更新 boostTicketsAt → getAssets 持续失败时
        // ticker(0.5s) 每次都重发、任务在 global 队列里排队积压 → 曾把 assets 接口刷成 403 风暴（~48次/分）
        // 并触发账号级 -6 风控。发起即节流后失败也安静 30s。
        boostTicketsAt = Date().timeIntervalSince1970
        DispatchQueue.global().async {
            if let assets = try? BaiduApi.getAssets() {
                DispatchQueue.main.async {
                    self.syncBoostTicketsFromAssets(assets)
                    self.mineAssets = assets
                    self.saveMineCache()
                }
            }
        }
    }

    // ---------- 退出登录 ----------

    func confirmLogout() {
        alert = AlertKind(title: "退出登录", message: "确定退出当前百度网盘账号？", confirm: "退出", cancel: "取消", onConfirm: { [weak self] in
            guard let self = self else { return }
            BaiduApi.cookie = ""
            Prefs.cookie = ""
            self.clearMineCache()
            self.loggedIn = false
            self.refreshMine()
            self.mineRiskText = "未登录"
            BaiduApi.cookie = ""
            self.loadDir("/")
            self.showToast("已退出登录")
        })
    }

    // =====================================================================
    // MARK: - 本地页逻辑
    // =====================================================================

    func sortLocal(_ urls: [URL]) -> [URL] {
        let key = Prefs.localSortKey
        let asc = Prefs.localSortAsc
        return urls.sorted { a, b in
            let ad = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let bd = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if ad != bd { return ad }
            let c: Int
            if key == "size" {
                let asz = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let bsz = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                c = asz < bsz ? -1 : (asz > bsz ? 1 : 0)
            } else if key == "time" {
                let am = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                let bm = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                c = am < bm ? -1 : (am > bm ? 1 : 0)
            } else {
                c = a.lastPathComponent.lowercased().compare(b.lastPathComponent.lowercased()).rawValue
            }
            return asc ? c < 0 : c > 0
        }
    }

    func loadLocal() {
        if localSearchShown && !localSearchQuery.isEmpty { doLocalSearch(); return }
        let fs = sortLocal(ArchiveUtil.listFiles(localCur))
        localShowPath = nil
        localItems = fs
        localEmptyVisible = fs.isEmpty
        localEmptyText = "没有下载好的文件"
    }

    func localGoUp() {
        if localSearchShown { exitLocalSearch(); return }
        let root = localRoot.standardizedFileURL.path
        let up = localCur.standardizedFileURL.deletingLastPathComponent()
        if up.path == root || up.path.hasPrefix(root + "/") {
            localCur = up
            loadLocal()
        }
    }

    func exitLocalSearch() {
        localSearchShown = false
        localSearchQuery = ""
        localShowPath = nil
        if tab == 2 { loadLocal() }
    }

    func doLocalSearch() {
        let q = localSearchQuery
        let ql = q.lowercased()
        let base = localCur
        DispatchQueue.global().async {
            var out: [URL] = []
            self.scanLocal(base, ql, &out, 0)
            out = self.sortLocal(out)
            DispatchQueue.main.async {
                if q != self.localSearchQuery || self.tab != 2 { return }
                self.localShowPath = base
                self.localItems = out
                self.localEmptyVisible = out.isEmpty
                self.localEmptyText = "没有匹配的文件"
            }
        }
    }

    private func scanLocal(_ dir: URL, _ ql: String, _ out: inout [URL], _ depth: Int) {
        if depth > 6 || out.count >= 300 { return }
        guard let ls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in ls where f.lastPathComponent.lowercased().contains(ql) { out.append(f) }
        for f in ls {
            let isDir = (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { scanLocal(f, ql, &out, depth + 1) }
        }
    }

    func enterLocalSel(_ f: URL) {
        if localSelMode { return }
        localSelMode = true
        localSelected = [f.path]
    }

    func exitLocalSel() {
        localSelMode = false
        localSelected = []
        loadLocal()
    }

    func toggleLocalSelected(_ f: URL) {
        if let i = localSelected.firstIndex(of: f.path) { localSelected.remove(at: i) }
        else { localSelected.append(f.path) }
        if localSelected.isEmpty { exitLocalSel() }
    }

    func localSelectedFiles() -> [URL] {
        localItems.filter { localSelected.contains($0.path) }
    }

    func uniqueChild(_ dir: URL, _ name: String) -> URL {
        var dst = dir.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: dst.path) { return dst }
        let dot = name.lastIndex(of: ".")
        let base = dot != nil ? String(name[..<dot!]) : name
        let ext = dot != nil ? String(name[dot!...]) : ""
        var i = 1
        while i < 1000 {
            dst = dir.appendingPathComponent("\(base) (\(i))\(ext)")
            if !FileManager.default.fileExists(atPath: dst.path) { return dst }
            i += 1
        }
        return dir.appendingPathComponent("\(base) (\(Int(Date().timeIntervalSince1970)))\(ext)")
    }

    static func deleteRecursive(_ f: URL) {
        try? FileManager.default.removeItem(at: f)
    }

    static func copyRecursive(_ src: URL, _ dst: URL) throws {
        try FileManager.default.copyItem(at: src, to: dst)
    }

    func pasteLocalClip() {
        guard let srcs = localClipFiles, !srcs.isEmpty else { return }
        let move = localClipMove
        let target = localCur
        localClipFiles = nil
        DispatchQueue.global().async {
            var ok = 0
            var err: String? = nil
            for src in srcs {
                do {
                    if src.deletingLastPathComponent().path == target.path { continue }
                    let dst = self.uniqueChild(target, src.lastPathComponent)
                    try AppModel.copyRecursive(src, dst)
                    if move { AppModel.deleteRecursive(src) }
                    ok += 1
                } catch { err = error.localizedDescription }
            }
            DispatchQueue.main.async {
                self.showToast("已粘贴 \(ok) 项" + (err == nil ? "" : "（有失败：\(err!)）"))
                if self.tab == 2 { self.loadLocal() }
            }
        }
    }

    func zipLocalFiles(_ fs: [URL]) {
        let name = fs.count == 1 ? stem(fs[0].lastPathComponent) + ".zip" : "压缩包.zip"
        let out = uniqueChild(localCur, name)
        exitLocalSel()
        showToast("正在压缩…")
        DispatchQueue.global().async {
            do {
                try LocalZip.zip(fs, out)
                DispatchQueue.main.async {
                    self.showToast("已压缩：" + out.lastPathComponent)
                    if self.tab == 2 { self.loadLocal() }
                }
            } catch {
                self.showToast("压缩失败：" + error.localizedDescription)
            }
        }
    }

    func stem(_ n: String) -> String {
        if let i = n.lastIndex(of: "."), i != n.startIndex { return String(n[..<i]) }
        return n
    }

    func showLocalProps(_ f: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: f.path)
        let isDir = (attrs?[.type] as? FileAttributeType) == .typeDirectory
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mdate = (attrs?[.modificationDate] as? Date) ?? Date()
        let sb = "名称：\(f.lastPathComponent)\n路径：\(f.path)\n大小：\(isDir ? "（文件夹）" : Fmt.humanSize(size))\n修改时间：\(Fmt.dateTimeSec(Int64(mdate.timeIntervalSince1970)))"
        alert = AlertKind(title: "属性", message: sb, confirm: "好", cancel: nil, onConfirm: nil)
    }

    func confirmDeleteLocalMulti(_ fs: [URL]) {
        let msg = fs.count == 1 ? "确定删除「\(fs[0].lastPathComponent)」？" : "确定删除选中的 \(fs.count) 项？"
        alert = AlertKind(title: "删除", message: msg, confirm: "删除", cancel: "取消", onConfirm: { [weak self] in
            DispatchQueue.global().async {
                for f in fs { AppModel.deleteRecursive(f) }
                DispatchQueue.main.async { self?.exitLocalSel() }
            }
        })
    }

    func renameLocalFile(_ f: URL) {
        alert = AlertKind(title: "重命名", message: nil, input: f.lastPathComponent, confirm: "确定", cancel: "取消", onConfirmInput: { [weak self] nn in
            let name = nn.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains("/") { self?.showToast("名称无效"); return }
            let dst = f.deletingLastPathComponent().appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dst.path) { self?.showToast("已存在同名文件"); return }
            do {
                try FileManager.default.moveItem(at: f, to: dst)
                self?.loadLocal()
            } catch { self?.showToast("重命名失败") }
        })
    }

    func newLocalFolder() {
        alert = AlertKind(title: "新建文件夹", message: nil, input: "", placeholder: "文件夹名", confirm: "创建", cancel: "取消", onConfirmInput: { [weak self] nn in
            guard let self = self else { return }
            let name = nn.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains("/") { self.showToast("名称无效"); return }
            let dir = self.localCur.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dir.path) { self.showToast("已存在同名项"); return }
            do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); self.loadLocal() }
            catch { self.showToast("创建失败") }
        })
    }

    func showLocalStorage() {
        if let v = try? localRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            let free = v.volumeAvailableCapacityForImportantUsage ?? 0
            let total = Int64(v.volumeTotalCapacity ?? 0)
            let msg = "可用 \(Fmt.humanSize(free)) / 共 \(Fmt.humanSize(total))\n（本应用下载目录所在分区）"
            alert = AlertKind(title: "存储空间", message: msg, confirm: "好", cancel: nil, onConfirm: nil)
        } else {
            showToast("读取存储信息失败")
        }
    }
}

/// 简单 zip 打包（LocalUtil.zipFiles 的移植，用 SSZipArchive 或手写 zip）
enum LocalZip {
    static func zip(_ srcs: [URL], _ out: URL) throws {
        // 用 SSZipArchive 逐项添加太难；用系统 zip 手写（存储/Deflate）——用 SSZipArchive.createZipFile
        // 通过临时目录聚合再压缩：创建临时父目录，把源放到同名下，然后压缩
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for s in srcs {
            try FileManager.default.copyItem(at: s, to: tmp.appendingPathComponent(s.lastPathComponent))
        }
        try? FileManager.default.removeItem(at: out)
        let ok = SSZipArchiveCreate.create(zip: out, dir: tmp)
        if !ok { throw IOException("压缩失败") }
    }
}
