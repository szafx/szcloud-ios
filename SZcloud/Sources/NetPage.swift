import SwiftUI

/// 网盘页（复刻安卓 pageFiles：顶栏/面包屑/搜索/排序筛选/类型胶囊/列表·网格/多选/FAB）
struct NetPage: View {
    @ObservedObject var M = AppModel.shared
    @ObservedObject var tick = Ticker.shared
    @State private var showMoreMenu = false
    @State private var showCrumbMenu = false

    var body: some View {
        if M.provider == "xunlei" {
            XunleiNetPage()
        } else {
            baiduBody
        }
    }

    private var baiduBody: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar.frame(height: 48)
                if showCrumb { crumbRow }
                searchRow
                if !M.chromeCollapsed {
                    filterRow
                    chipsRow
                }
                content
            }

            // 全屏透明层：点空白关掉锚点菜单
            if showMoreMenu || showCrumbMenu {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture {
                        showMoreMenu = false
                        showCrumbMenu = false
                    }
                if showMoreMenu {
                    VStack {
                        HStack {
                            Spacer()
                            AnchoredMenu(items: ["全盘搜索", "刷新", "选择文件"],
                                         icons: ["ic_search_fill", "ic_v_refresh", "ic_v_selectbox"],
                                         checkedIndex: -1) { i in
                                showMoreMenu = false
                                if i == 0 { M.askGlobalSearch() }
                                else if i == 1 {
                                    if M.netSearchMode { M.runNetSearch(M.netSearchKey) }
                                    else { M.loadDir(M.currentPath) }
                                } else { M.enterSelMode() }
                            }
                            .padding(.trailing, 8)
                        }
                        Spacer()
                    }
                    .padding(.top, 44)
                }
                if showCrumbMenu {
                    VStack {
                        HStack {
                            AnchoredMenu(items: breadcrumbItems, checkedIndex: breadcrumbItems.count - 1) { w in
                                showCrumbMenu = false
                                M.loadDir(breadcrumbItems[w])
                            }
                            .padding(.leading, 8)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.top, 84)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !M.selMode {
                ZStack {
                    Circle().fill(C.fab).frame(width: 56, height: 56)
                        .shadow(color: Color.black.opacity(0.22), radius: 6, x: 0, y: 3)
                    Text("＋").font(.system(size: 26)).foregroundColor(.white)
                }
                .padding(.trailing, 16)
                .padding(.bottom, 14)
                .contentShape(Circle())
                .onTapGesture { M.sheet = .fabSheet }
            }
        }
        .overlay(alignment: .bottom) {
            if M.selMode { selBottomBar }
        }
    }

    // MARK: - 顶栏

    private var activeTasks: Int {
        TaskManager.shared.list().filter {
            $0.status == BFTask.QUEUED || $0.status == BFTask.PREPARING || $0.status == BFTask.DOWNLOADING
        }.count
    }

    private var topBar: some View {
        Group {
            if M.selMode {
                HStack(spacing: 0) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(C.link)
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.exitSelMode() }
                    Text("已选中\(M.selectedPaths.count)个文件")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(C.textMain)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                    Text("全选")
                        .font(.system(size: 15))
                        .foregroundColor(C.link)
                        .padding(8)
                        .contentShape(Rectangle())
                        .onTapGesture { M.selectAllFiles() }
                }
                .padding(.horizontal, 12)
            } else {
                HStack(spacing: 0) {
                    Text("百度网盘 ▾")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(C.textMain)
                        .contentShape(Rectangle())
                        .onTapGesture { M.askProviderSwitch() }
                    Spacer()
                    Icon(name: "ic_v_settings", size: 24, tint: C.textMid)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                        .onTapGesture { M.sheet = .settings }
                    HStack(spacing: 0) {
                        Icon(name: "ic_v_transfer", size: 26, tint: C.textMid)
                        if activeTasks > 0 {
                            Text("·\(activeTasks)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(C.badgeRed)
                        }
                    }
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
                    .onTapGesture { M.switchTab(1) }
                    Icon(name: "ic_dots", size: 28, tint: C.textMid)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                        .onTapGesture { showMoreMenu = true }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
            }
        }
    }

    // MARK: - 面包屑

    private var showCrumb: Bool {
        M.netSearchMode || M.recentMode || M.currentPath != "/"
    }

    private var crumbText: String {
        if M.netSearchMode { return "全盘搜索：" + M.netSearchKey }
        if M.recentMode { return M.recentList.isEmpty ? "最近文件" : "最近文件（\(M.recentList.count) 项）" }
        return "我的网盘" + M.currentPath
    }

    private var breadcrumbItems: [String] {
        var paths = ["/"]
        if M.currentPath != "/" {
            var sb = ""
            for part in M.currentPath.split(separator: "/") {
                sb += "/" + part
                paths.append(sb)
            }
        }
        return paths
    }

    private var crumbRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_v_back", size: 24, tint: C.textMid)
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
                .onTapGesture {
                    if M.netSearchMode { M.exitNetSearch() }
                    else if M.recentMode { M.exitRecentMode() }
                    else { M.loadDir(BaiduApi.dirOf(M.currentPath)) }
                }
            Text(crumbText)
                .font(.system(size: 13))
                .foregroundColor(C.textMid)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !M.netSearchMode && !M.recentMode { showCrumbMenu = true }
                }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.bottom, 2)
    }

    // MARK: - 搜索框

    private var searchRow: some View {
        HStack(spacing: 0) {
            Icon(name: "ic_search_fill", size: 18, tint: C.textMid)
            TextField("搜索网盘文件", text: $M.searchQuery)
                .font(.system(size: 14))
                .foregroundColor(C.textMain)
                .padding(.leading, 8)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .onChange(of: M.searchQuery) { _ in M.applyView() }
            if !M.searchQuery.isEmpty {
                Text("✕")
                    .font(.system(size: 13))
                    .foregroundColor(Color(hex: 0x9097A5))
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        M.searchQuery = ""
                        M.applyView()
                    }
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 12)
        .background(C.chipBg)
        .cornerRadius(18)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    // MARK: - 排序 / 筛选 / 视图

    private var sortLabel: String {
        let k = Prefs.sortKey
        let asc = Prefs.sortAsc
        if k == "time" { return asc ? "按修改时间" : "智能排序" }
        if k == "name" { return "按文件名" }
        return "按文件大小"
    }

    private var filterRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(sortLabel)
                    .font(.system(size: 13))
                    .foregroundColor(C.textMid)
                Icon(name: "ic_v_sort", size: 16, tint: C.textMid)
            }
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture { M.sheet = .sortSheet }
            HStack(spacing: 0) {
                Text("筛选")
                    .font(.system(size: 13))
                    .foregroundColor(C.textMid)
                Icon(name: "ic_v_funnel", size: 16, tint: C.textMid)
            }
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .padding(.leading, 14)
            .contentShape(Rectangle())
            .onTapGesture { M.sheet = .filterSheet }
            Spacer()
            Icon(name: M.gridMode ? "ic_v_list" : "ic_v_grid", size: 20, tint: C.textMid)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
                .onTapGesture { M.gridMode.toggle() }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
    }

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("最近文件", selected: M.recentMode) { M.enterRecentMode() }
                ForEach(AppModel.TYPE_NAMES, id: \.self) { name in
                    chip(name, selected: !M.recentMode && M.typeFilter == name) {
                        if M.recentMode {
                            M.recentMode = false
                            M.recentList = []
                        }
                        M.typeFilter = name
                        M.applyView()
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 4)
    }

    private func chip(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Text(name)
            .font(.system(size: 12, weight: selected ? .bold : .regular))
            // 1.2.24: 选中胶囊双态（深色模式=亮底深字；原 .white + C.textMain 在深色下白底白字看不清）
            .foregroundColor(selected ? C.chipSelFg : Color(hex: 0x8A94A6))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(selected ? C.chipSelBg : C.chipBg)
            .cornerRadius(8)
            .contentShape(Rectangle())
            .onTapGesture { action() }
    }

    // MARK: - 列表内容

    private var content: some View {
        ZStack {
            ScrollView {
                GeometryReader { geo in
                    Color.clear.preference(key: NetScrollOffsetKey.self,
                                           value: geo.frame(in: .named("netScroll")).minY)
                }
                .frame(height: 0)
                if M.gridMode {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                        ForEach(M.viewFiles) { f in gridCell(f) }
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(M.viewFiles) { f in fileRow(f) }
                    }
                }
                Color.clear.frame(height: 70)
            }
            .coordinateSpace(name: "netScroll")
            .refreshable { await refresh() }
            .onPreferenceChange(NetScrollOffsetKey.self) { y in
                DispatchQueue.main.async {
                    let collapse = y < -8
                    if collapse != M.chromeCollapsed { M.chromeCollapsed = collapse }
                }
            }
            if M.emptyVisible {
                Text(M.emptyText)
                    .font(.system(size: 14))
                    .foregroundColor(C.textSub)
                    .padding(.bottom, 60)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refresh() async {
        if M.netSearchMode { M.runNetSearch(M.netSearchKey) }
        else if M.recentMode { M.enterRecentMode() }
        else { M.loadDir(M.currentPath) }
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    private func subText(_ f: BFile) -> String {
        if M.netSearchMode || M.recentMode {
            return BaiduApi.dirOf(f.path) + " · " + (f.isDir ? "文件夹" : Fmt.sizeB(f.size))
        }
        if f.isDir { return Fmt.dateTime(f.mtime) }
        return Fmt.dateTime(f.mtime) + " · " + Fmt.sizeB(f.size)
    }

    private func fileRow(_ f: BFile) -> some View {
        let checked = M.selMode && M.selectedPaths.contains(f.path)
        return HStack(spacing: 0) {
            Icon(name: FileIcons.listIcon(f), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name)
                    .font(.system(size: 15))
                    .foregroundColor(C.textMain)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subText(f))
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
                    if !M.selMode { M.enterSelMode(f) }
                    else { M.toggleSelected(f.path) }
                }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(checked ? C.selRow : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if M.selMode { M.toggleSelected(f.path) }
            else if f.isDir { M.loadDir(f.path) }
            else { M.onFileClick(f) }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            if !M.selMode { M.enterSelMode(f) }
        }
    }

    private func gridCell(_ f: BFile) -> some View {
        let checked = M.selMode && M.selectedPaths.contains(f.path)
        return VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: 0xF5F6F8))
                    .frame(height: 92)
                    .frame(maxWidth: .infinity)
                Icon(name: FileIcons.gridIcon(f), size: 54)
                CircleCheck(checked: checked, size: 17)
                    .padding(6)
            }
            Text(f.name)
                .font(.system(size: 12))
                .foregroundColor(C.textMain)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 30, alignment: .top)
                .padding(.top, 5)
        }
        .padding(5)
        .background(checked ? C.selRow : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if M.selMode { M.toggleSelected(f.path) }
            else if f.isDir { M.loadDir(f.path) }
            else { M.onFileClick(f) }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            if !M.selMode { M.enterSelMode(f) }
        }
    }

    // MARK: - 多选底部操作栏（双排 4 格）

    private var selBottomBar: some View {
        VStack(spacing: 0) {
            Hairline(color: C.barBorder)   // 1.2.24: 加深界限线 + 浅灰底，与白底底部导航区分
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_download", label: "下载") { M.doBatchDownload(M.selectedPaths) }
                OpButton(icon: "ic_op_share", label: "分享") { opShare() }
                OpButton(icon: "ic_op_delete", label: "删除") { opDelete() }
                OpButton(icon: "ic_op_rename", label: "重命名") { opRename() }
            }
            HStack(spacing: 0) {
                OpButton(icon: "ic_op_copy", label: "复制到") { opCopyMove("copy") }
                OpButton(icon: "ic_op_move", label: "移动到") { opCopyMove("move") }
                OpButton(icon: "ic_op_info", label: "属性") { opInfo() }
                Color.clear.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        }
        .frame(height: 116)
        .background(C.barBg)
    }

    private func opShare() {
        let items = M.selectedBFiles()
        if items.isEmpty { return }
        M.exitSelMode()
        M.shareNetFiles(items)
    }

    private func opDelete() {
        let items = M.selectedBFiles()
        if items.isEmpty { return }
        M.exitSelMode()
        M.confirmDeleteNet(items)
    }

    private func opRename() {
        let items = M.selectedBFiles()
        if items.count != 1 {
            M.showToast("请只选 1 项")
            return
        }
        M.exitSelMode()
        M.renameNetFile(items[0])
    }

    private func opInfo() {
        let items = M.selectedBFiles()
        if items.count != 1 {
            M.showToast("请只选 1 项")
            return
        }
        M.exitSelMode()
        M.showNetProps(items[0])
    }

    private func opCopyMove(_ opera: String) {
        let items = M.selectedBFiles()
        if items.isEmpty { return }
        M.exitSelMode()
        M.sheet = .dirPicker(opera: opera, items: items)
    }
}

struct NetScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
