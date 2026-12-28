import SwiftUI

struct XlCrumb: Equatable {
    var id: String
    var name: String
}

/// 迅雷云盘页面状态（独立于百度 AppModel）
final class XunleiModel: ObservableObject {
    static let shared = XunleiModel()

    @Published var loggedIn = XunleiApi.isLoggedIn
    @Published var showLogin = false
    @Published var stack: [XlCrumb] = [XlCrumb(id: "", name: "迅雷云盘")]
    @Published var files: [XlFile] = []
    @Published var loading = false
    @Published var err = ""
    @Published var selMode = false
    @Published var selected: Set<String> = []
    // 全盘搜索
    @Published var searchMode = false
    @Published var searchKey = ""
    @Published var searchResults: [XlFile] = []
    // 分享
    @Published var shareVisible = false
    @Published var shareBusy = false
    @Published var shareId = ""
    @Published var sharePassCodeToken = ""
    @Published var shareOwner = ""
    @Published var shareStack: [XlCrumb] = [XlCrumb(id: "", name: "资源分享")]
    @Published var shareFiles: [XlFile] = []
    @Published var sharePicked: Set<String> = []

    private init() {}

    var curId: String { stack.last?.id ?? "" }
    var pathText: String { stack.map { $0.name }.joined(separator: " / ") }

    // MARK: - 列表

    func load() {
        guard XunleiApi.isLoggedIn else { loggedIn = false; return }
        if loading { return }
        loading = true
        err = ""
        let pid = curId
        DispatchQueue.global().async {
            do {
                let fs = try XunleiApi.listFiles(pid)
                DispatchQueue.main.async {
                    self.loading = false
                    self.files = fs
                    self.exitSel()
                }
            } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    self.files = []
                    self.err = error.localizedDescription
                }
            }
        }
    }

    func enter(_ f: XlFile) {
        stack.append(XlCrumb(id: f.id, name: f.name))
        files = []
        load()
    }

    func back() {
        if searchMode { exitSearch(); return }
        if stack.count > 1 { stack.removeLast(); load() }
    }

    func gotoRoot() {
        if stack.count > 1 { stack = [stack[0]]; load() }
    }

    // MARK: - 多选

    func enterSel(_ f: XlFile) {
        selMode = true
        selected = [f.id]
    }

    func toggleSel(_ f: XlFile) {
        if selected.contains(f.id) { selected.remove(f.id) } else { selected.insert(f.id) }
    }

    func exitSel() {
        selMode = false
        selected = []
    }

    func selectedFiles() -> [XlFile] {
        files.filter { selected.contains($0.id) }
    }

    func downloadSelected() {
        let fs = selectedFiles().filter { !$0.isDir }
        exitSel()
        if fs.isEmpty { AppModel.shared.showToast("没有可下载的文件"); return }
        for f in fs {
            XunleiManager.shared.addCloud(fileId: f.id, name: f.name, size: f.size)
        }
        AppModel.shared.showToast("已加入下载（迅雷）：\(fs.count) 项")
    }

    // MARK: - 搜索

    func runSearch(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespaces)
        if k.isEmpty { return }
        searchKey = k
        searchMode = true
        searchResults = []
        loading = true
        DispatchQueue.global().async {
            do {
                let r = try XunleiApi.searchDrive(k)
                DispatchQueue.main.async {
                    self.loading = false
                    self.searchResults = r
                }
            } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    self.err = error.localizedDescription
                }
            }
        }
    }

    func exitSearch() {
        searchMode = false
        searchKey = ""
        searchResults = []
        load()
    }

    // MARK: - 分享（游客读）

    static func looksLikeXunleiShare(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("pan.xunlei.com/s/") { return true }
        if text.contains("#x"), text.hasSuffix("#") || text.contains("# ") { return true }
        return false
    }

    /// 解析文本 → (shareId, pwd)：pan.xunlei.com/s/<id>?pwd=… / #x<code># / 中文云盘口令
    static func parseShare(_ text: String) throws -> (id: String, pwd: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "#x"), let e = t[r.upperBound...].firstIndex(of: "#") {
            let code = String(t[r.upperBound..<e])
            if !code.isEmpty {
                let url = try XunleiApi.resolveDlj(code)
                if let p = parseXunleiLink(url) { return p }
                throw IOException("口令指向的不是迅雷云盘分享")
            }
        }
        if let p = parseXunleiLink(t) { return p }
        if !t.contains("http") && t.count <= 40 && !t.contains("\n") {
            let loc = try XunleiApi.resolveKouling(t)
            if let p = parseXunleiLink(loc) { return p }
        }
        throw IOException("不是迅雷云盘分享链接/口令")
    }

    static func parseXunleiLink(_ s: String) -> (id: String, pwd: String)? {
        guard let r = s.range(of: "pan.xunlei.com/s/") else { return nil }
        let rest = String(s[r.upperBound...])
        var id = ""
        for ch in rest {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" { id.append(ch) } else { break }
        }
        if id.isEmpty { return nil }
        var pwd = ""
        if let pr = rest.range(of: "pwd=") {
            for ch in rest[pr.upperBound...] {
                if ch.isLetter || ch.isNumber { pwd.append(ch) } else { break }
            }
        }
        return (id, pwd)
    }

    /// 打开分享文本（链接/口令均可）；提取码缺失/错误会弹输入框
    func openShareText(_ text: String, pwd: String = "") {
        AppModel.shared.showToast("解析迅雷分享…")
        DispatchQueue.global().async {
            do {
                let p = try XunleiModel.parseShare(text)
                self.openShare(id: p.id, pwd: pwd.isEmpty ? p.pwd : pwd, text: text)
            } catch {
                DispatchQueue.main.async { AppModel.shared.showToast(error.localizedDescription) }
            }
        }
    }

    func openShare(id: String, pwd: String, text: String) {
        DispatchQueue.global().async {
            do {
                let info = try XunleiApi.shareInfo(id, passCode: pwd)
                DispatchQueue.main.async {
                    switch info.status {
                    case "OK":
                        self.shareId = id
                        self.sharePassCodeToken = info.passCodeToken
                        self.shareOwner = info.ownerName
                        self.shareStack = [XlCrumb(id: "", name: "资源分享")]
                        self.shareFiles = info.files
                        self.sharePicked = []
                        self.shareVisible = true
                    case "PASS_CODE_EMPTY", "PASS_CODE_ERROR":
                        let wrong = info.status == "PASS_CODE_ERROR"
                        AppModel.shared.alert = AlertKind(
                            title: wrong ? "提取码错误，请重新输入" : "该分享需要提取码",
                            input: "", placeholder: "提取码", confirm: "确定", cancel: "取消",
                            onConfirmInput: { p in self.openShare(id: id, pwd: p, text: text) })
                    default:
                        AppModel.shared.showToast("分享不可用：\(info.statusText.isEmpty ? info.status : info.statusText)")
                    }
                }
            } catch {
                DispatchQueue.main.async { AppModel.shared.showToast(error.localizedDescription) }
            }
        }
    }

    func shareEnter(_ f: XlFile) {
        shareStack.append(XlCrumb(id: f.id, name: f.name))
        loadShareDir(f.id)
    }

    func shareBack() {
        if shareStack.count > 1 {
            shareStack.removeLast()
            loadShareDir(shareStack.last?.id ?? "")
        }
    }

    private func loadShareDir(_ parentId: String) {
        shareBusy = true
        let sid = shareId, pct = sharePassCodeToken
        DispatchQueue.global().async {
            do {
                let fs = try XunleiApi.shareDetail(shareId: sid, parentId: parentId, passCodeToken: pct, pageToken: "")
                DispatchQueue.main.async {
                    self.shareBusy = false
                    self.shareFiles = fs
                }
            } catch {
                DispatchQueue.main.async {
                    self.shareBusy = false
                    AppModel.shared.showToast(error.localizedDescription)
                }
            }
        }
    }

    func shareSave() {
        let ids = Array(sharePicked)
        if ids.isEmpty { AppModel.shared.showToast("先勾选文件"); return }
        shareBusy = true
        let sid = shareId, pct = sharePassCodeToken
        DispatchQueue.global().async {
            do {
                _ = try XunleiApi.shareRestore(shareId: sid, passCodeToken: pct, fileIds: ids)
                DispatchQueue.main.async {
                    self.shareBusy = false
                    self.shareVisible = false
                    AppModel.shared.showToast("已保存 \(ids.count) 项到迅雷云盘")
                    if XunleiApi.isLoggedIn { self.gotoRoot() }
                }
            } catch {
                DispatchQueue.main.async {
                    self.shareBusy = false
                    AppModel.shared.showToast(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - 迅雷网盘页

struct XunleiNetPage: View {
    @ObservedObject var M = AppModel.shared
    @ObservedObject var X = XunleiModel.shared
    @State private var showMore = false
    @State private var pickerMode: String? = nil
    @State private var pickerStack: [XlCrumb] = []
    @State private var pickerDirs: [XlFile] = []

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar.frame(height: 48)
                if X.searchMode || X.stack.count > 1 { crumbRow }
                content
            }
            if showMore {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture { showMore = false }
                VStack {
                    HStack {
                        Spacer()
                        AnchoredMenu(items: ["新建文件夹", "全盘搜索", "添加磁力", "刷新"],
                                     icons: ["ic_new_folder", "ic_search_fill", "ic_ft_bt", "ic_v_refresh"],
                                     checkedIndex: -1) { i in
                            showMore = false
                            if i == 0 { askNewFolder() }
                            else if i == 1 { askSearch() }
                            else if i == 2 { askMagnet() }
                            else { X.load() }
                        }
                        .padding(.trailing, 8)
                    }
                    Spacer()
                }
                .padding(.top, 44)
            }
            if let pm = pickerMode { dirPickerOverlay(pm) }
        }
        .overlay(alignment: .bottom) {
            if X.selMode { selBottomBar }
        }
        .fullScreenCover(isPresented: $X.showLogin) { XunleiLoginView() }
        .onAppear {
            if XunleiApi.isLoggedIn && X.files.isEmpty && !X.loading { X.load() }
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        Group {
            if X.selMode {
                HStack(spacing: 0) {
                    Text("取消").font(.system(size: 15)).foregroundColor(C.link).padding(8)
                        .contentShape(Rectangle()).onTapGesture { X.exitSel() }
                    Text("已选中\(X.selected.count)个文件")
                        .font(.system(size: 17, weight: .bold)).foregroundColor(C.textMain)
                        .frame(maxWidth: .infinity)
                    Text("全选").font(.system(size: 15)).foregroundColor(C.link).padding(8)
                        .contentShape(Rectangle()).onTapGesture {
                            X.selected = Set(X.files.map { $0.id })
                        }
                }
                .padding(.horizontal, 12)
            } else {
                HStack(spacing: 0) {
                    Text("迅雷云盘 ▾")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(C.textMain)
                        .contentShape(Rectangle())
                        .onTapGesture { M.askProviderSwitch() }
                    Spacer()
                    Icon(name: "ic_v_transfer", size: 26, tint: C.textMid)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                        .onTapGesture { M.switchTab(1) }
                    Icon(name: "ic_dots", size: 28, tint: C.textMid)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                        .onTapGesture { showMore = true }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
            }
        }
    }

    private var crumbRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_back", size: 24, tint: C.textMid)
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
                .onTapGesture { X.back() }
            Text(X.searchMode ? "全盘搜索：" + X.searchKey : X.pathText)
                .font(.system(size: 13))
                .foregroundColor(C.textMid)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.bottom, 2)
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        if !X.loggedIn {
            VStack(spacing: 16) {
                Spacer()
                Text("登录迅雷云盘")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(C.textMain)
                Text("短信验证码登录（与迅雷 App 同一账号体系）")
                    .font(.system(size: 12))
                    .foregroundColor(C.textSub)
                Text("去登录")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 36)
                    .frame(height: 44)
                    .background(C.fab)
                    .cornerRadius(22)
                    .contentShape(Rectangle())
                    .onTapGesture { X.showLogin = true }
                Spacer()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let showFiles = X.searchMode ? X.searchResults : X.files
                        ForEach(showFiles) { f in fileRow(f) }
                        Color.clear.frame(height: 80)
                    }
                }
                .refreshable {
                    if X.searchMode { X.runSearch(X.searchKey) } else { X.load() }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                if X.loading {
                    ProgressView().tint(C.textSub)
                } else if !X.searchMode && !X.err.isEmpty {
                    Text("加载失败：" + X.err)
                        .font(.system(size: 13))
                        .foregroundColor(C.redErr)
                        .padding(.bottom, 60)
                } else if (X.searchMode ? X.searchResults.isEmpty : X.files.isEmpty) {
                    Text(X.searchMode ? "没有搜索结果" : "（空文件夹）")
                        .font(.system(size: 14))
                        .foregroundColor(C.textSub)
                        .padding(.bottom, 60)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func fileRow(_ f: XlFile) -> some View {
        let checked = X.selMode && X.selected.contains(f.id)
        return HStack(spacing: 0) {
            Icon(name: f.isDir ? "ic_ft_folder" : FileIcons.listIcon(name: f.name), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name)
                    .font(.system(size: 15))
                    .foregroundColor(C.textMain)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(f.isDir ? f.mtime : (f.mtime + " · " + Fmt.sizeB(f.size)))
                    .font(.system(size: 11))
                    .foregroundColor(Color(hex: 0xA9B2C3))
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            Spacer(minLength: 0)
            CircleCheck(checked: checked, size: 22)
                .frame(width: 38, height: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !X.selMode { X.enterSel(f) } else { X.toggleSel(f) }
                }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(checked ? C.selRow : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if X.selMode { X.toggleSel(f) }
            else if f.isDir {
                if X.searchMode {
                    X.searchMode = false
                    X.stack = [XlCrumb(id: "", name: "迅雷云盘"), XlCrumb(id: f.id, name: f.name)]
                    X.load()
                } else {
                    X.enter(f)
                }
            } else {
                XunleiManager.shared.addCloud(fileId: f.id, name: f.name, size: f.size)
                M.showToast("已加入下载（迅雷）：" + f.name)
            }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            if !X.selMode { X.enterSel(f) }
        }
    }

    private var selBottomBar: some View {
        VStack(spacing: 0) {
            Hairline(color: C.barBorder)
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_download", label: "下载") { X.downloadSelected() }
                OpButton(icon: "ic_op_delete", label: "删除") { confirmDelete() }
                OpButton(icon: "ic_op_rename", label: "重命名") { askRename() }
                OpButton(icon: "ic_op_copy", label: "复制到") { openPicker("copy") }
            }
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_move", label: "移动到") { openPicker("move") }
                Color.clear.frame(maxWidth: .infinity).padding(.vertical, 8)
                Color.clear.frame(maxWidth: .infinity).padding(.vertical, 8)
                Color.clear.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        }
        .frame(height: 116)
        .background(C.barBg)
    }

    // MARK: 操作

    private func askNewFolder() {
        let pid = X.curId
        M.alert = AlertKind(title: "新建文件夹（\(X.pathText)）", input: "", placeholder: "文件夹名",
                            confirm: "创建", cancel: "取消", onConfirmInput: { name in
            let n = name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return }
            DispatchQueue.global().async {
                do {
                    _ = try XunleiApi.mkdir(parentId: pid, name: n)
                    DispatchQueue.main.async {
                        M.showToast("已创建：" + n)
                        X.load()
                    }
                } catch { DispatchQueue.main.async { M.showToast(error.localizedDescription) } }
            }
        })
    }

    private func askSearch() {
        M.alert = AlertKind(title: "迅雷全盘搜索 / 打开分享", input: "", placeholder: "关键词 / 分享链接 / 口令 / 磁力",
                            confirm: "搜索", cancel: "取消", onConfirmInput: { text in
            let t = text.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return }
            if t.lowercased().hasPrefix("magnet:") {
                XunleiManager.shared.addMagnet(t)
                M.showToast("已添加磁力下载")
            } else if XunleiModel.looksLikeXunleiShare(t) {
                X.openShareText(t)
            } else if t.contains("pan.xunlei.com") || t.contains("http") {
                X.openShareText(t)
            } else {
                X.runSearch(t)
            }
        })
    }

    private func askMagnet() {
        M.alert = AlertKind(title: "添加磁力链接", input: "", placeholder: "magnet:?xt=urn:btih:…",
                            confirm: "下载", cancel: "取消", onConfirmInput: { text in
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            let task = XunleiManager.shared.addMagnet(t)
            if task.status == XunleiManager.FAILED {
                M.showToast(task.error.isEmpty ? "磁力链接无效" : task.error)
            } else {
                M.showToast("已添加磁力下载")
            }
        })
    }

    private func confirmDelete() {
        let ids = Array(X.selected)
        let n = ids.count
        M.alert = AlertKind(title: "删除 \(n) 项到回收站？", message: nil, confirm: "删除", cancel: "取消", onConfirm: {
            X.exitSel()
            DispatchQueue.global().async {
                do {
                    try XunleiApi.batchTrash(ids)
                    DispatchQueue.main.async {
                        M.showToast("已删除 \(n) 项")
                        X.load()
                    }
                } catch { DispatchQueue.main.async { M.showToast(error.localizedDescription) } }
            }
        })
    }

    private func askRename() {
        let fs = X.selectedFiles()
        if fs.count != 1 { M.showToast("请只选 1 项"); return }
        let f = fs[0]
        M.alert = AlertKind(title: "重命名", input: f.name, placeholder: "新名字", confirm: "确定", cancel: "取消",
                            onConfirmInput: { name in
            let n = name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty || n == f.name { return }
            X.exitSel()
            DispatchQueue.global().async {
                do {
                    try XunleiApi.renameFile(f.id, newName: n)
                    DispatchQueue.main.async {
                        M.showToast("已重命名")
                        X.load()
                    }
                } catch { DispatchQueue.main.async { M.showToast(error.localizedDescription) } }
            }
        })
    }

    private func openPicker(_ mode: String) {
        pickerMode = mode
        pickerStack = [XlCrumb(id: "", name: "迅雷云盘")]
        loadPickerDirs("")
    }

    private func loadPickerDirs(_ pid: String) {
        pickerDirs = []
        DispatchQueue.global().async {
            do {
                let fs = try XunleiApi.listFiles(pid).filter { $0.isDir }
                DispatchQueue.main.async { pickerDirs = fs }
            } catch {
                DispatchQueue.main.async { M.showToast(error.localizedDescription) }
            }
        }
    }

    private func dirPickerOverlay(_ mode: String) -> some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text(mode == "copy" ? "复制到…" : "移动到…")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(C.textMain)
                    Spacer()
                    Text("✕").font(.system(size: 16)).foregroundColor(C.textSub).padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { pickerMode = nil }
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                HStack(spacing: 0) {
                    Icon(name: "ic_v_back", size: 20, tint: C.textMid)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if pickerStack.count > 1 {
                                pickerStack.removeLast()
                                loadPickerDirs(pickerStack.last?.id ?? "")
                            }
                        }
                    Text(pickerStack.map { $0.name }.joined(separator: " / "))
                        .font(.system(size: 12)).foregroundColor(C.textSub).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                Hairline()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pickerDirs) { d in
                            HStack(spacing: 10) {
                                Icon(name: "ic_ft_folder", size: 28)
                                Text(d.name).font(.system(size: 14)).foregroundColor(C.textMain).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                pickerStack.append(XlCrumb(id: d.id, name: d.name))
                                loadPickerDirs(d.id)
                            }
                        }
                    }
                }
                .frame(maxHeight: 300)
                Hairline()
                Button(action: { submitPicker(mode) }) {
                    Text("放到这里（\(pickerStack.last?.name ?? "")）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(C.fab)
                        .cornerRadius(22)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: 380)
            .background(C.bg)
            .cornerRadius(16)
            .padding(.horizontal, 20)
        }
    }

    private func submitPicker(_ mode: String) {
        let ids = Array(X.selected)
        let to = pickerStack.last?.id ?? ""
        pickerMode = nil
        X.exitSel()
        DispatchQueue.global().async {
            do {
                if mode == "copy" { try XunleiApi.batchCopy(ids, toParentId: to) }
                else { try XunleiApi.batchMove(ids, toParentId: to) }
                DispatchQueue.main.async {
                    M.showToast(mode == "copy" ? "已复制 \(ids.count) 项" : "已移动 \(ids.count) 项")
                    X.load()
                }
            } catch { DispatchQueue.main.async { M.showToast(error.localizedDescription) } }
        }
    }
}

// MARK: - 迅雷短信登录页

struct XunleiLoginView: View {
    @ObservedObject var X = XunleiModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var err = ""
    @State private var countdown = 0
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            C.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Spacer()
                    Text("✕")
                        .font(.system(size: 18))
                        .foregroundColor(C.textMain)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            X.showLogin = false
                            dismiss()
                        }
                }
                .padding(.top, 6)

                Spacer()

                Text("登录迅雷云盘")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(C.textMain)
                Text("短信验证码登录")
                    .font(.system(size: 13))
                    .foregroundColor(C.textGray)

                TextField("手机号", text: $phone)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 16))
                    .foregroundColor(C.textMain)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(C.sectionGray)
                    .cornerRadius(10)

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
                    Button(action: doLogin) {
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

                Button(action: doSend) {
                    Text(countdown > 0 ? "重新发送（\(countdown)s）" : (sent ? "重新发送验证码" : "发送验证码"))
                        .font(.system(size: 13))
                        .foregroundColor(countdown > 0 || busy ? C.textHint : C.link)
                        .frame(maxWidth: .infinity)
                }
                .disabled(countdown > 0 || busy)

                Spacer()
                Spacer()
            }
            .padding(.horizontal, 24)
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }

    private func doSend() {
        let p = phone.trimmingCharacters(in: .whitespaces)
        guard p.count >= 11 else { err = "请输入 11 位手机号"; return }
        busy = true
        err = ""
        DispatchQueue.global().async {
            do {
                try XunleiApi.sendSms(p)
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

    private func doLogin() {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard c.count >= 4 else { err = "请输入短信验证码"; return }
        busy = true
        err = ""
        DispatchQueue.global().async {
            do {
                try XunleiApi.login(c)
                DispatchQueue.main.async {
                    busy = false
                    X.loggedIn = true
                    X.showLogin = false
                    X.load()
                    AppModel.shared.showToast("迅雷云盘登录成功")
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

// MARK: - 迅雷分享页（资源分享）

struct XunleiShareLayer: View {
    @ObservedObject var X = XunleiModel.shared

    var body: some View {
        if X.shareVisible {
            ZStack {
                C.bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    ZStack {
                        Text("资源分享")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(C.textMain)
                        HStack {
                            Text("‹")
                                .font(.system(size: 28))
                                .foregroundColor(C.textMain)
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if X.shareStack.count > 1 { X.shareBack() }
                                    else { X.shareVisible = false }
                                }
                            Spacer()
                        }
                    }
                    .frame(height: 44)
                    HStack(spacing: 0) {
                        ZStack {
                            Circle().fill(Color(hex: 0x2E8FFF)).frame(width: 34, height: 34)
                            Text(X.shareOwner.isEmpty ? "迅" : String(X.shareOwner.prefix(1)).uppercased())
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                        }
                        Text(X.shareOwner.isEmpty ? "迅雷用户" : X.shareOwner)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(C.textMain)
                            .padding(.leading, 8)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    HStack {
                        Text(X.shareStack.map { $0.name }.joined(separator: " / "))
                            .font(.system(size: 12))
                            .foregroundColor(C.textSub)
                            .lineLimit(1)
                        Spacer()
                        Text(X.sharePicked.isEmpty ? "勾选要保存的文件" : "已选 \(X.sharePicked.count) 项")
                            .font(.system(size: 12))
                            .foregroundColor(C.link)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    Hairline()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(X.shareFiles) { f in
                                let checked = X.sharePicked.contains(f.id)
                                HStack(spacing: 0) {
                                    Icon(name: f.isDir ? "ic_ft_folder" : FileIcons.listIcon(name: f.name), size: 36)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.name).font(.system(size: 14)).foregroundColor(C.textMain).lineLimit(2)
                                        Text(f.isDir ? f.mtime : (f.mtime + " · " + Fmt.sizeB(f.size)))
                                            .font(.system(size: 11))
                                            .foregroundColor(Color(hex: 0xA9B2C3))
                                    }
                                    .padding(.leading, 10)
                                    Spacer(minLength: 0)
                                    CircleCheck(checked: checked, size: 22)
                                        .frame(width: 38, height: 44)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if checked { X.sharePicked.remove(f.id) } else { X.sharePicked.insert(f.id) }
                                        }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if f.isDir { X.shareEnter(f) }
                                    else if checked { X.sharePicked.remove(f.id) } else { X.sharePicked.insert(f.id) }
                                }
                            }
                            if X.shareFiles.isEmpty && !X.shareBusy {
                                Text("（空文件夹）")
                                    .font(.system(size: 13))
                                    .foregroundColor(C.textSub)
                                    .padding(.top, 30)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Hairline()
                    HStack {
                        Spacer()
                        Text(X.shareBusy ? "处理中…" : "保存到迅雷云盘")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 26)
                            .frame(height: 42)
                            .background(X.sharePicked.isEmpty || X.shareBusy ? C.fab.opacity(0.4) : C.link)
                            .clipShape(RoundedCornerShape(radius: 21, corners: [.topLeft, .bottomLeft, .topRight, .bottomRight]))
                            .contentShape(Rectangle())
                            .onTapGesture { X.shareSave() }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}

// MARK: - 传输页的迅雷任务行

struct XlTaskRow: View {
    let t: XlTask
    @ObservedObject var xlm = XunleiManager.shared

    private func fmtSpeed(_ bps: Int64) -> String {
        if bps <= 0 { return "0 B/s" }
        if bps < 1024 { return "\(bps) B/s" }
        if bps < 1048576 { return String(format: "%.0f KB/s", Double(bps) / 1024.0) }
        return String(format: "%.1f MB/s", Double(bps) / 1048576.0)
    }

    private var statusLine: String {
        switch t.status {
        case XunleiManager.DONE: return "已完成 · " + Fmt.sizeB(t.size)
        case XunleiManager.FAILED: return "失败：" + t.error
        case XunleiManager.PAUSED: return "已暂停 · \(pct)%"
        case XunleiManager.CANCELED: return "已取消"
        case XunleiManager.PREPARING: return t.isMagnet ? "解析磁力…" : "准备中…"
        default:
            var s = "下载中 \(pct)%"
            if t.speed > 0 { s += " · " + fmtSpeed(t.speed) }
            return s
        }
    }

    private var pct: Int {
        t.size > 0 ? Int(min(100, max(0, t.done * 100 / t.size))) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Icon(name: t.isMagnet ? "ic_ft_bt" : FileIcons.listIcon(name: t.name), size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(C.textMain)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text((t.isMagnet ? "磁力 · " : "迅雷云盘 · ") + statusLine)
                        .font(.system(size: 11))
                        .foregroundColor(t.status == XunleiManager.FAILED ? C.redErr : C.textSub)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                controls
            }
            if t.status == XunleiManager.DOWNLOADING || t.status == XunleiManager.PAUSED {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(C.chipBg).frame(height: 3)
                        Capsule().fill(C.link).frame(width: max(0, g.size.width * CGFloat(pct) / 100.0), height: 3)
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var controls: some View {
        switch t.status {
        case XunleiManager.DOWNLOADING, XunleiManager.QUEUED, XunleiManager.PREPARING:
            HStack(spacing: 6) {
                ctlBtn("⏸", "暂停") { XunleiManager.shared.pause(t) }
                ctlBtn("✕", "取消") { XunleiManager.shared.cancel(t) }
            }
        case XunleiManager.PAUSED:
            ctlBtn("▶", "继续") { XunleiManager.shared.resume(t) }
            ctlBtn("✕", "取消") { XunleiManager.shared.cancel(t) }
        case XunleiManager.FAILED:
            ctlBtn("↻", "重试") { XunleiManager.shared.retry(t) }
            ctlBtn("✕", "删除") { XunleiManager.shared.remove(t) }
        default:
            ctlBtn("✕", "删除") { XunleiManager.shared.remove(t) }
        }
    }

    private func ctlBtn(_ sym: String, _ tip: String, _ action: @escaping () -> Void) -> some View {
        Text(sym)
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(C.textMid)
            .frame(width: 30, height: 30)
            .background(C.chipBg)
            .clipShape(Circle())
            .contentShape(Circle())
            .onTapGesture { action() }
    }
}
