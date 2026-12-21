import SwiftUI

struct ImageRoute: Identifiable {
    let id = UUID()
    let url: URL
}

struct TextRoute: Identifiable {
    let id = UUID()
    let url: URL
}

/// 本地页（复刻安卓 pageLocal：行内全路径面包屑 / 搜索 / 排序 / 多选 / 剪贴板 / 操作菜单）
struct LocalPage: View {
    @ObservedObject var M = AppModel.shared
    @ObservedObject var tick = Ticker.shared
    @State private var showSortMenu = false
    @State private var showMoreMenu = false
    @State private var imageRoute: ImageRoute? = nil
    @State private var textRoute: TextRoute? = nil

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if M.localSelMode { localSelBar } else { localHeader }
                clipBar
                ZStack {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(M.localItems, id: \.self) { f in localRow(f) }
                        }
                    }
                    if M.localEmptyVisible {
                        Text(M.localEmptyText)
                            .font(.system(size: 14))
                            .foregroundColor(C.textSub)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showSortMenu || showMoreMenu {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture {
                        showSortMenu = false
                        showMoreMenu = false
                    }
                if showSortMenu {
                    VStack {
                        HStack {
                            AnchoredMenu(items: sortOpts.map { $0.0 }, checkedIndex: sortChecked) { w in
                                showSortMenu = false
                                Prefs.localSortKey = sortOpts[w].1
                                Prefs.localSortAsc = sortOpts[w].2
                                M.loadLocal()
                            }
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.top, 82)
                    .padding(.leading, 16)
                }
                if showMoreMenu {
                    VStack {
                        HStack {
                            Spacer()
                            AnchoredMenu(items: ["新建文件夹", "存储空间信息", "刷新"],
                                         icons: ["ic_up_newfolder", "ic_op_info", "ic_v_refresh"],
                                         checkedIndex: -1) { w in
                                showMoreMenu = false
                                if w == 0 { M.newLocalFolder() }
                                else if w == 1 { M.showLocalStorage() }
                                else { M.loadLocal() }
                            }
                            .padding(.trailing, 8)
                        }
                        Spacer()
                    }
                    .padding(.top, 82)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if M.localSelMode { localSelBottomBar }
        }
        .fullScreenCover(item: $imageRoute) { r in ImageViewerScreen(url: r.url) }
        .fullScreenCover(item: $textRoute) { r in TextViewerScreen(url: r.url) }
        .onReceive(tick.$n) { _ in
            if M.tab == 2 && M.localSearchQuery.isEmpty {
                let now = Date().timeIntervalSince1970
                if now - M.lastLocalReload >= 1.2 {
                    M.lastLocalReload = now
                    M.loadLocal()
                }
            }
        }
    }

    // MARK: - 头部（面包屑 + 搜索 + 排序）

    private var crumbParts: [(String, URL)] {
        var out: [(String, URL)] = [("本地", M.localRoot)]
        let rp = M.localRoot.standardizedFileURL.path
        let cp = M.localCur.standardizedFileURL.path
        if cp.hasPrefix(rp) && cp.count > rp.count {
            var sb = rp
            for part in cp.dropFirst(rp.count).split(separator: "/") {
                sb += "/" + part
                out.append((String(part), URL(fileURLWithPath: sb)))
            }
        }
        return out
    }

    private var crumbSearchText: String {
        "搜索：\(M.localSearchQuery)（\(M.localItems.count) 项）"
    }

    private var localHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: { M.localGoUp() }) {
                    Icon(name: "ic_v_back", size: 24, tint: C.textMid)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if M.localSearchShown {
                    Text(crumbSearchText)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(C.textMain)
                        .lineLimit(1)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 6)
                    Spacer(minLength: 0)
                } else {
                    ScrollViewReader { sr in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                let parts = crumbParts
                                ForEach(0..<parts.count, id: \.self) { i in
                                    if i > 0 {
                                        Text(" / ")
                                            .font(.system(size: 16))
                                            .foregroundColor(C.textLight)
                                    }
                                    let cur = i == parts.count - 1
                                    Text(parts[i].0)
                                        .font(.system(size: 16, weight: cur ? .bold : .regular))
                                        .foregroundColor(cur ? C.textMain : C.textGray)
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if cur { return }
                                            if M.localSearchShown { M.exitLocalSearch() }
                                            M.localCur = parts[i].1
                                            M.loadLocal()
                                        }
                                }
                                Color.clear.frame(width: 1, height: 1).id("crumbEnd")
                            }
                        }
                        .onAppear { sr.scrollTo("crumbEnd", anchor: .trailing) }
                        .onChange(of: M.localCur) { _ in
                            DispatchQueue.main.async {
                                withAnimation { sr.scrollTo("crumbEnd", anchor: .trailing) }
                            }
                        }
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .padding(.bottom, 2)

            HStack(spacing: 0) {
                Icon(name: "ic_search_fill", size: 18, tint: C.textMid)
                TextField("搜索本地文件", text: $M.localSearchQuery)
                    .font(.system(size: 14))
                    .foregroundColor(C.textMain)
                    .padding(.leading, 8)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .onChange(of: M.localSearchQuery) { q in
                        if M.tab != 2 { return }
                        if q.isEmpty {
                            M.localSearchShown = false
                            M.localShowPath = nil
                            M.loadLocal()
                        } else {
                            M.localSearchShown = true
                            M.doLocalSearch()
                        }
                    }
                if !M.localSearchQuery.isEmpty {
                    Text("✕")
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: 0x9097A5))
                        .padding(4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            M.localSearchQuery = ""
                            M.exitLocalSearch()
                        }
                }
            }
            .frame(height: 36)
            .padding(.horizontal, 12)
            .background(C.chipBg)
            .cornerRadius(18)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)

            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("排序")
                        .font(.system(size: 13))
                        .foregroundColor(C.textMid)
                    Icon(name: "ic_v_sort", size: 16, tint: C.textMid)
                }
                .padding(.trailing, 4)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { showSortMenu = true }
                Spacer()
                Icon(name: "ic_dots", size: 24, tint: C.textMid)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
                    .onTapGesture { showMoreMenu = true }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
        }
    }

    // MARK: - 多选栏 / 剪贴板条

    private var localSelBar: some View {
        HStack(spacing: 0) {
            Text("取消")
                .font(.system(size: 15))
                .foregroundColor(C.link)
                .padding(8)
                .contentShape(Rectangle())
                .onTapGesture { M.exitLocalSel() }
            Text("已选 \(M.localSelected.count) 项")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(C.textMain)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Text("全选")
                .font(.system(size: 15))
                .foregroundColor(C.link)
                .padding(8)
                .contentShape(Rectangle())
                .onTapGesture { M.localSelected = M.localItems.map { $0.path } }
        }
        .padding(.horizontal, 12)
    }

    /// 本地多选底部控制面板（网盘 selBottomBar 同款：双排 OpButton，图标+11sp 文字）
    private var localSelBottomBar: some View {
        let single = M.localSelected.count == 1
        return VStack(spacing: 0) {
            Hairline(color: C.barBorder)   // 1.2.24: 加深界限线 + 浅灰底，与底部导航区分
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_share", label: "分享") { pickOp("分享") }
                OpButton(icon: "ic_op_copy", label: "复制") { pickOp("复制") }
                OpButton(icon: "ic_op_move", label: "移动") { pickOp("移动") }
                OpButton(icon: "ic_ft_archive", label: "压缩为 zip") { pickOp("压缩为 zip") }
            }
            HStack(spacing: 0) {
                OpButton(icon: "ic_v_transfer", label: "上传到网盘") { pickOp("上传到网盘") }
                OpButton(icon: "ic_op_delete", label: "删除") { pickOp("删除") }
                if single {
                    OpButton(icon: "ic_op_rename", label: "重命名") { pickOp("重命名") }
                    OpButton(icon: "ic_op_share", label: "导出到…") { pickOp("导出到…") }
                    OpButton(icon: "ic_op_info", label: "属性") { pickOp("属性") }
                } else {
                    OpButton(icon: "ic_op_info", label: "属性") { pickOp("属性") }
                    Color.clear.frame(maxWidth: .infinity).padding(.vertical, 8)
                }
            }
        }
        .frame(height: 116)
        .background(C.barBg)
    }

    private var clipBar: some View {
        Group {
            if let clip = M.localClipFiles, !clip.isEmpty {
                HStack(spacing: 0) {
                    Text("剪贴板：" + (M.localClipMove ? "移动" : "复制") + " \(clip.count) 项")
                        .font(.system(size: 12))
                        .foregroundColor(C.clipText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("粘贴到这里")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(C.link)
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.pasteLocalClip() }
                    Text("取消")
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: 0x888888))
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.localClipFiles = nil }
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(C.clipBg)
            }
        }
    }

    // MARK: - 列表行

    private func isImageName(_ low: String) -> Bool {
        for e in [".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".heic", ".heif"] where low.hasSuffix(e) { return true }
        return false
    }

    private func isTextName(_ low: String) -> Bool {
        let exts = [".txt", ".log", ".md", ".json", ".xml", ".ini", ".conf", ".cfg", ".csv", ".nfo",
                    ".srt", ".ass", ".ssa", ".yml", ".yaml", ".js", ".css", ".html", ".htm", ".java",
                    ".py", ".kt", ".properties", ".toml", ".sh", ".bat"]
        for e in exts where low.hasSuffix(e) { return true }
        return false
    }

    private func openLocalFile(_ f: URL) {
        let name = f.lastPathComponent
        let low = name.lowercased()
        if BaiduApi.isVideoName(name) { M.playLocalFile(f); return }
        if isImageName(low) { imageRoute = ImageRoute(url: f); return }
        if isTextName(low) { textRoute = TextRoute(url: f); return }
        if ArchiveUtil.extKind(name) != nil || ArchiveUtil.sniff(f) != nil {
            if ExtractManager.shared.isBusy {
                M.showToast("已有解压任务在进行中")
                return
            }
            _ = ExtractManager.shared.start(f)
            return
        }
        ShareSheet.present([f])
    }

    private func localRow(_ f: URL) -> some View {
        let name = f.lastPathComponent
        let vals = try? f.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let isDir = vals?.isDirectory ?? false
        let checked = M.localSelMode && M.localSelected.contains(f.path)
        let iconName = isDir ? "ic_ft_folder" : FileIcons.listIcon(name: name)
        let f2 = DateFormatter()
        f2.locale = Locale(identifier: "zh_CN")
        f2.dateFormat = "yyyy-MM-dd HH:mm"
        let mdate = vals?.contentModificationDate ?? Date()
        var sub = f2.string(from: mdate)
        if !isDir { sub = f2.string(from: mdate) + " · " + Fmt.sizeB(Int64(vals?.fileSize ?? 0)) }
        if let root = M.localShowPath {
            let rp = root.standardizedFileURL.path
            let pp = f.deletingLastPathComponent().standardizedFileURL.path
            var rel = pp.hasPrefix(rp) ? String(pp.dropFirst(rp.count)) : pp
            if rel.hasPrefix("/") { rel.removeFirst() }
            if rel.isEmpty { rel = "/" }
            sub = rel + " · " + sub
        }
        return HStack(spacing: 0) {
            Icon(name: iconName, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 15))
                    .foregroundColor(C.textMain)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundColor(Color(hex: 0xA9B2C3))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, 12)
            Spacer(minLength: 0)
            CircleCheck(checked: checked, size: 22)
                .frame(width: 38, height: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    // 同安卓 LocalAdapter：正常态点圈=长按（进选择并选中），选择态=切换
                    if M.localSelMode { M.toggleLocalSelected(f) }
                    else { M.enterLocalSel(f) }
                }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(checked ? C.selRow : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if M.localSelMode { M.toggleLocalSelected(f) }
            else if isDir {
                if M.localSearchShown { M.exitLocalSearch() }
                M.localCur = f
                M.loadLocal()
            } else {
                openLocalFile(f)
            }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            if !M.localSelMode { M.enterLocalSel(f) }
        }
    }

    // MARK: - 排序菜单 / 操作菜单

    private let sortOpts: [(String, String, Bool)] = [
        ("名称 ↑", "name", true), ("名称 ↓", "name", false),
        ("大小 ↓", "size", false), ("大小 ↑", "size", true),
        ("时间 ↓（最新）", "time", false), ("时间 ↑", "time", true),
    ]

    private var sortChecked: Int {
        let k = Prefs.localSortKey
        let asc = Prefs.localSortAsc
        for (i, o) in sortOpts.enumerated() where o.1 == k && o.2 == asc { return i }
        return 0
    }


    private func pickOp(_ op: String) {
        let fs = M.localSelectedFiles()
        if fs.isEmpty { return }
        switch op {
        case "分享":
            shareLocalFiles(fs)
        case "复制":
            M.localClipFiles = fs
            M.localClipMove = false
            M.exitLocalSel()
            M.showToast("已复制 \(fs.count) 项，进入目标目录点「粘贴到这里」")
        case "移动":
            M.localClipFiles = fs
            M.localClipMove = true
            M.exitLocalSel()
            M.showToast("已准备移动 \(fs.count) 项，进入目标目录点「粘贴到这里」")
        case "压缩为 zip":
            M.zipLocalFiles(fs)
        case "上传到网盘":
            M.exitLocalSel()
            M.sheet = .uploadMode(files: fs)
        case "删除":
            M.confirmDeleteLocalMulti(fs)
        case "导出到…":
            M.exitLocalSel()
            ShareSheet.present([fs[0]])
        case "重命名":
            M.exitLocalSel()
            M.renameLocalFile(fs[0])
        case "属性":
            M.showLocalProps(fs[0])
        default:
            break
        }
    }

    private func shareLocalFiles(_ fs: [URL]) {
        var files: [URL] = []
        for f in fs {
            let isDir = (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir { files.append(f) }
        }
        if files.isEmpty {
            M.showToast("文件夹不能直接分享")
            return
        }
        ShareSheet.present(files)
    }
}
