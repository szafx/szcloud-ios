import SwiftUI
import AVFoundation
import UIKit
import Combine
import UniformTypeIdentifiers

/// 播放会话（mpv + 弹幕画布 + 播放列表 + 弹幕搜索状态）
final class PlayerCore: ObservableObject {
    let mpv = MPVController()
    let canvas = DanmakuCanvas()
    let spec: AppModel.PlayerSpec
    var pip: PiPController? = nil

    @Published var index: Int
    @Published var showDanmaku: Bool = DanmakuSettings.isShow
    @Published var danmaku: Danmaku? = nil
    @Published var candidates: [Danmaku] = []
    @Published var searching = false
    @Published var searchError: String? = nil
    @Published var repeatOne = false
    @Published var scaleMode = 0
    @Published var netErr: String? = nil
    @Published var loadingNet = false
    @Published var speedPreview: Double? = nil   // 长按倍速时的提示
    @Published var currentDlink: String? = nil   // 在线播放的直链（投屏代理用）
    @Published var pipActive = false             // 画中画是否激活（按钮图标切换）

    init(spec: AppModel.PlayerSpec) {
        self.spec = spec
        self.index = spec.index
        // mpv 是嵌套 ObservableObject，PlayerScreen 不会自动订阅它：
        // 不转发 objectWillChange 的话进度条/暂停图标只在 controlsVisible 切换重绘时才刷新（1.2.36 用户反馈）
        mpv.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &bag)
    }

    private var bag = Set<AnyCancellable>()

    var currentTitle: String {
        if index >= 0 && index < spec.playlist.count {
            return (spec.playlist[index] as NSString).lastPathComponent
        }
        return spec.title
    }

    var currentAddress: String {
        if index >= 0 && index < spec.playlist.count { return spec.playlist[index] }
        return spec.netMode ? spec.netPath : spec.path
    }

    func start() {
        mpv.start()
        // 画中画：mpv 的 AVSampleBufferDisplayLayer 作为 PiP 内容源；自动 PiP（回主屏自动弹小窗）
        let p = PiPController(sampleBufferDisplayLayer: mpv.displayLayer)
        p.delegate = self
        pip = p
        p.setAutoStartEnabled(true)
        canvas.currentTime = { [weak self] in self?.mpv.position ?? 0 }
        canvas.isPlaying = { [weak self] in
            guard let self = self else { return false }
            return !self.mpv.paused && !self.mpv.buffering
        }
        canvas.enabled = showDanmaku
        canvas.timeOffsetMs = DanmakuSettings.timeOffsetMs
        play(index)
    }

    func play(_ i: Int) {
        guard i >= 0, i < spec.playlist.count else { return }
        index = i
        netErr = nil
        currentDlink = nil
        if spec.netMode {
            loadingNet = true
            let item = spec.playlist[i]
            DispatchQueue.global().async { [weak self] in
                do {
                    let dlink = try BaiduApi.mediaInfo(item)
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingNet = false
                        self.currentDlink = dlink
                        self.mpv.load(dlink,
                                      headers: ["Cookie": BaiduApi.cookie, "Referer": "https://pan.baidu.com/"],
                                      startAt: 0, ua: BaiduApi.UA_DL)
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingNet = false
                        self.netErr = (error as? IOException)?.message ?? error.localizedDescription
                    }
                }
            }
        } else {
            mpv.load(spec.playlist[i])
        }
    }

    func next() {
        if index + 1 < spec.playlist.count { play(index + 1) }
        else { AppModel.shared.showToast("已是最后一个视频") }
    }

    func prev() {
        if index - 1 >= 0 { play(index - 1) }
        else { AppModel.shared.showToast("已是第一个视频") }
    }

    func toggleDanmakuShow() {
        showDanmaku.toggle()
        DanmakuSettings.putShow(showDanmaku)
        canvas.enabled = showDanmaku
    }

    func setRepeat(_ on: Bool) {
        repeatOne = on
        mpv.setLoopFile(on)
    }

    func searchDanmaku(_ keyword: String, _ episode: String) {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        if kw.isEmpty {
            searchError = "请输入关键词"
            return
        }
        searching = true
        searchError = nil
        candidates = []
        DanmakuApi.search(kw, episode, success: { [weak self] list in
            guard let self = self else { return }
            self.searching = false
            self.candidates = list
            if list.isEmpty { self.searchError = "没有找到弹幕" }
        }, error: { [weak self] msg in
            guard let self = self else { return }
            self.searching = false
            self.searchError = msg
        })
    }

    func selectDanmaku(_ d: Danmaku) {
        danmaku = d
        guard let url = d.url as String? else { return }
        DanmakuLoader.load(url, cacheKey: nil) { [weak self] localURL in
            let items = DanmakuParser.parse(localURL)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.canvas.items = items
                if !self.showDanmaku {
                    self.showDanmaku = true
                    DanmakuSettings.putShow(true)
                    self.canvas.enabled = true
                }
                AppModel.shared.showToast("已加载弹幕：\(d.displayName)（\(items.count) 条）")
            }
        }
    }

    // MARK: - 投屏（DLNA）

    func startCast(_ d: CastManager.Device) {
        let src: CastManager.Source
        if spec.netMode {
            guard let dl = currentDlink else {
                AppModel.shared.showToast("还没拿到播放地址，稍等一下再试")
                return
            }
            src = .http(dl, ["Cookie": BaiduApi.cookie, "Referer": "https://pan.baidu.com/", "User-Agent": BaiduApi.UA_DL])
        } else {
            src = .file(currentAddress)
        }
        AppModel.shared.showToast("正在投屏到 \(d.name)…")
        CastManager.shared.cast(to: d, source: src, title: currentTitle) { [weak self] ok, msg in
            if ok { self?.mpv.setPaused(true) }
            AppModel.shared.showToast(msg)
        }
    }

    func stopCast() {
        CastManager.shared.stopCast()
        AppModel.shared.showToast("已停止投屏")
    }

    // MARK: - 画中画

    func togglePiP() {
        guard let p = pip else {
            AppModel.shared.showToast("画中画不可用")
            return
        }
        if p.isPictureInPictureActive {
            p.stopPictureInPicture()
        } else if p.isPictureInPicturePossible {
            p.startPictureInPicture()
        } else {
            AppModel.shared.showToast("画中画暂不可用（视频加载中或系统不支持）")
        }
    }

    // 注：投屏=手机只把一个可独立播放的链接交给电视（DLNA），手机不做暂停/进度/停止联动
    //（用户要求：手机只投屏不控制；退出播放器电视继续播）

    // MARK: - seek 兜底（1.2.43: iPhone17/iOS27 反馈拖/点进度条后一直缓冲卡住）

    private var seekGuardGen = 0

    /// 先走 mpv 原生 seek；4 秒后还在缓冲（或位置没动）→ 重新解析 dlink 从目标时间重载
    func seekWithRecover(_ t: Double) {
        PlayerDiag.log("seek -> \(String(format: "%.1f", t))")
        mpv.seek(to: t)
        seekGuardGen &+= 1
        let gen = seekGuardGen
        let target = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self, self.seekGuardGen == gen, !self.mpv.paused else { return }
            let stuck = self.mpv.buffering || abs(self.mpv.position - target) > 8
            if stuck {
                PlayerDiag.log("seek recover: buffering=\(self.mpv.buffering) pos=\(String(format: "%.1f", self.mpv.position)) target=\(String(format: "%.1f", target))")
                self.reloadAt(target)
            }
        }
    }

    func reloadAt(_ t: Double) {
        if spec.netMode {
            loadingNet = true
            let item = spec.playlist[index]
            DispatchQueue.global().async { [weak self] in
                do {
                    let dlink = try BaiduApi.mediaInfo(item)
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingNet = false
                        self.currentDlink = dlink
                        self.mpv.load(dlink,
                                      headers: ["Cookie": BaiduApi.cookie, "Referer": "https://pan.baidu.com/"],
                                      startAt: t, ua: BaiduApi.UA_DL)
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingNet = false
                        self.netErr = (error as? IOException)?.message ?? error.localizedDescription
                    }
                }
            }
        } else {
            mpv.load(spec.playlist[index], startAt: t)
        }
    }
}

// MARK: - 画中画代理（PlayerCore）

extension PlayerCore: PiPControllerDelegate {
    func pipController(_ controller: PiPController, willStartPictureInPicture: Bool) {}
    func pipController(_ controller: PiPController, didStartPictureInPicture: Bool) {
        DispatchQueue.main.async { self.pipActive = true }
    }
    func pipController(_ controller: PiPController, willStopPictureInPicture: Bool) {}
    func pipController(_ controller: PiPController, didStopPictureInPicture: Bool) {
        DispatchQueue.main.async { self.pipActive = false }
    }
    func pipController(_ controller: PiPController, restoreUserInterfaceForPictureInPictureStop completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
    func pipControllerPlay(_ controller: PiPController) {
        mpv.setPaused(false)
        pip?.setPlaybackRate(1.0)
    }
    func pipControllerPause(_ controller: PiPController) {
        mpv.setPaused(true)
        pip?.setPlaybackRate(0.0)
    }
    func pipController(_ controller: PiPController, skipByInterval interval: CMTime) {
        mpv.seekBy(CMTimeGetSeconds(interval))
    }
    func pipControllerIsPlaying(_ controller: PiPController) -> Bool {
        !mpv.paused
    }
    func pipControllerDuration(_ controller: PiPController) -> Double {
        mpv.duration
    }
    func pipControllerCurrentPosition(_ controller: PiPController) -> Double {
        mpv.position
    }
}

enum PlayerSheet: Identifiable {
    case speed
    case track(Int)
    case info
    case setting
    case danmakuSearch
    case danmakuQuick
    case cast

    var id: String {
        switch self {
        case .speed: return "speed"
        case .track(let t): return "track-\(t)"
        case .info: return "info"
        case .setting: return "setting"
        case .danmakuSearch: return "danmakuSearch"
        case .danmakuQuick: return "danmakuQuick"
        case .cast: return "cast"
        }
    }
}

enum PlayerWidget: Equatable {
    case seek
    case bright
    case volume
    case speed
    case episode
}

/// 播放器全屏页（fongmi 播放器移植：mpv 内核 + 弹幕 + 手势 + 控制条 + 弹层）
struct PlayerScreen: View {
    let spec: AppModel.PlayerSpec
    @StateObject private var core: PlayerCore
    @Environment(\.dismiss) private var dismiss

    @State private var controlsVisible = true
    @State private var locked = false
    @State private var hideGen = 0
    @State private var sheet: PlayerSheet? = nil
    @State private var widget: PlayerWidget? = nil
    @State private var widgetText = ""

    // 手势中间状态
    @State private var dragStartPos = 0.0
    @State private var dragSeekTarget = 0.0
    @State private var seeking = false
    @State private var dragStartBright = 0.5
    @State private var dragStartVol = 100.0
    @State private var holdingSpeed = false
    @State private var savedSpeed = 1.0
    @State private var subFilePicker = false
    @State private var fakeLandscape = false

    init(spec: AppModel.PlayerSpec) {
        self.spec = spec
        _core = StateObject(wrappedValue: PlayerCore(spec: spec))
    }

    var body: some View {
        GeometryReader { geo in
            // 1.2.37: LC 等容器里系统横屏请求无效 → UI 自转兜底（fakeLandscape：把横屏内容旋转 90° 画进竖屏）
            let rotated = fakeLandscape
            let size = rotated ? CGSize(width: geo.size.height, height: geo.size.width) : geo.size
            ZStack {
                Color.black.ignoresSafeArea()
                MPVVideoView(controller: core.mpv)
                    .ignoresSafeArea()
                DanmakuOverlay(canvas: core.canvas)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                // 系统音量桥（隐藏的 MPVolumeView，手势改系统音量用）
                SystemVolumeBridge()
                    .frame(width: 1, height: 1)
                    .opacity(0.02)
                    .allowsHitTesting(false)

                // 手势层（覆盖全屏，在控制条之下）
                if !locked {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(dragGesture(size))
                        .onTapGesture(count: 2) { core.mpv.togglePause() }
                        .onTapGesture(count: 1) { toggleControls() }
                        // 长按 3 倍速：旧 onLongPressGesture(perform:+onPressingChanged:) 在 iOS16/18 上
                        // 识别瞬间先回调 onPressingChanged(false) 再 perform → 松手后锁死 3 倍速。
                        // 改 LongPressGesture.sequenced(before: DragGesture)：按住 0.4s 进入 .second 开始
                        // 3 倍速，松手 onEnded 恢复。
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.4, maximumDistance: 40)
                                .sequenced(before: DragGesture(minimumDistance: 0))
                                .onChanged { v in
                                    if case .second(true, _) = v { startHoldSpeed() }
                                }
                                .onEnded { _ in endHoldSpeed() }
                        )
                }

                // 加载 / 缓冲 / 错误
                if core.loadingNet || core.mpv.starting || core.mpv.buffering {
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(core.loadingNet ? "获取播放地址…" : (core.mpv.starting ? "加载中…" : "缓冲中…"))
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                if let e = core.netErr {
                    VStack(spacing: 12) {
                        Text("播放地址获取失败")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                        Text(e)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 30)
                        Text("重试")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 8)
                            .background(Color(hex: 0x06A7FF))
                            .cornerRadius(18)
                            .onTapGesture { core.play(core.index) }
                    }
                }

                // 控制条
                if controlsVisible && !locked {
                    controlsLayer(size)
                        .transition(.opacity)
                }

                // 手势提示 widget
                if let w = widget {
                    VStack {
                        HStack(spacing: 6) {
                            Icon(name: widgetIcon(w), size: 18, tint: .white)
                                .opacity(w == .speed ? 0 : 1)
                            Text(widgetText)
                                .font(.system(size: 14))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(8)
                        Spacer()
                    }
                    .padding(.top, 28)
                    .allowsHitTesting(false)
                }

                // 锁屏状态下的解锁按钮
                if locked {
                    VStack {
                        Spacer()
                        HStack {
                            Icon(name: "ic_control_lock_on", size: 24, tint: .white)
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.35))
                                .clipShape(Circle())
                                .contentShape(Circle())
                                .onTapGesture {
                                    locked = false
                                    showControls()
                                }
                            Spacer()
                        }
                        .padding(.leading, 18)
                        .padding(.bottom, 18)
                    }
                }

                // 弹层
                if let s = sheet {
                    playerSheet(s, size)
                }
            }
            .frame(width: size.width, height: size.height)
            .rotationEffect(.degrees(rotated ? 90 : 0))
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            forceOrientation(.landscape)
            core.start()
            NowPlaying.shared.onPlay = { [weak core] in core?.mpv.setPaused(false) }
            NowPlaying.shared.onPause = { [weak core] in core?.mpv.setPaused(true) }
            NowPlaying.shared.onToggle = { [weak core] in core?.mpv.togglePause() }
            NowPlaying.shared.onSeek = { [weak core] t in core?.mpv.seek(to: t) }
            NowPlaying.shared.start()
            scheduleHide()
            // LC 等容器环境 requestGeometryUpdate 不生效（默认竖屏）→ 0.35s 还竖：先试老式 UIDevice 方向 hack，
            // 再等 0.3s 还竖 → UI 自转（假横屏）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if !fakeLandscape && currentOrientation() == .portrait {
                    legacyForceOrientation(.landscape)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if !fakeLandscape && currentOrientation() == .portrait {
                            fakeLandscape = true
                            PlayerDiag.log("onAppear: system stayed portrait → fakeLandscape")
                        }
                    }
                }
            }
        }
        .onDisappear {
            // 投屏不随播放器退出而停（手机只投屏不控制，电视自己播）；要停就在投屏弹层点「停止投屏」
            core.pip?.setAutoStartEnabled(false)
            core.pip?.stopPictureInPicture()
            NowPlaying.shared.stop()
            core.mpv.stop()
            forceOrientation(.portrait)
            fakeLandscape = false
        }
        .onReceive(core.mpv.$position) { pos in
            // 用户物理横过来（系统已真横屏）→ 撤掉假横屏自转
            if fakeLandscape {
                let o = currentOrientation()
                if o == .landscapeLeft || o == .landscapeRight { fakeLandscape = false }
            }
            core.pip?.setCurrentTimeFromSeconds(pos, duration: core.mpv.duration)
            NowPlaying.shared.update(title: core.currentTitle, position: pos,
                                     duration: core.mpv.duration, rate: core.mpv.paused ? 0 : 1)
        }
        .onReceive(core.mpv.$paused) { p in
            core.pip?.setPlaybackRate(p ? 0 : 1)
            core.pip?.updatePlaybackState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerCloseSheet)) { _ in
            sheet = nil
            showControls()
        }
        .onReceive(core.mpv.$eofCount) { n in
            if n > 0 && !core.repeatOne {
                if core.index + 1 < spec.playlist.count { core.play(core.index + 1) }
            }
        }
        .fileImporter(isPresented: $subFilePicker, allowedContentTypes: subTypes, allowsMultipleSelection: false) { res in
            if case .success(let urls) = res, let u = urls.first {
                let ok = u.startAccessingSecurityScopedResource()
                let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: u, to: dst)) != nil {
                    core.mpv.addSubtitle(dst.path)
                    AppModel.shared.showToast("已加载字幕：" + u.lastPathComponent)
                }
                if ok { u.stopAccessingSecurityScopedResource() }
            }
        }
    }

    private var subTypes: [UTType] {
        var t: [UTType] = [.plainText]
        for ext in ["srt", "ass", "ssa", "vtt"] {
            if let u = UTType(filenameExtension: ext) { t.append(u) }
        }
        return t
    }

    // MARK: - 控制条

    private func toggleControls() {
        if controlsVisible {
            controlsVisible = false
        } else {
            showControls()
        }
    }

    private func showControls() {
        controlsVisible = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideGen &+= 1
        let gen = hideGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if hideGen == gen && !locked {
                withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
            }
        }
    }

    private func mediaInfoText() -> String {
        let hw = core.mpv.hwdecCurrent
        let hwText = (hw.isEmpty || hw == "no") ? "软解" : "硬解"
        let codec = core.mpv.videoCodec.isEmpty ? "—" : core.mpv.videoCodec.uppercased()
        let h = core.mpv.videoH
        let resText: String
        if h >= 2000 { resText = "4K" }
        else if h >= 1000 { resText = "1080P" }
        else if h >= 700 { resText = "720P" }
        else if h > 0 { resText = "\(h)P" }
        else { resText = "—" }
        let fpsText = core.mpv.fps > 1 ? "\(Int(core.mpv.fps.rounded()))FPS" : "—"
        let srcText = spec.netMode ? "在线" : "本地"
        return "\(hwText)·\(codec)·\(resText)·\(fpsText)·\(srcText)"
    }

    private func controlsLayer(_ size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [Color.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 110)
                Spacer()
                LinearGradient(colors: [.clear, Color.black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 170)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                // 顶栏
                HStack(spacing: 0) {
                    playerIconButton("ic_control_close") { dismiss() }
                    Text(core.currentTitle)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 10)
                    Spacer(minLength: 8)
                    playerIconButton("ic_control_info") { openSheet(.info) }
                    playerIconButton("ic_control_cast") { openSheet(.cast) }
                    pipButton()
                    playerIconButton("ic_control_setting") { openSheet(.setting) }
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .frame(height: 56)

                Spacer()

                // 底部
                VStack(spacing: 0) {
                    Text(mediaInfoText())
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                    seekBar
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                    HStack {
                        Text(timeStr(seeking ? dragSeekTarget : core.mpv.position))
                        Spacer()
                        Text(timeStr(core.mpv.duration))
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.8))
                    .padding(.horizontal, 16)
                    .padding(.top, -6)
                    HStack(spacing: 0) {
                        Icon(name: core.mpv.paused ? "ic_op_play" : "ic_op_pause", size: 22, tint: .white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                            .onTapGesture { core.mpv.togglePause(); scheduleHide() }
                        Icon(name: "ic_widget_forward", size: 20, tint: .white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                            .onTapGesture { core.next(); scheduleHide() }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                actionText(String(format: "%.1fx", core.mpv.speed)) { openSheet(.speed) }
                                actionText("轨道") { openSheet(.track(2)) }
                                actionText("弹幕") { openSheet(.danmakuSearch) }
                                actionText("循环", active: core.repeatOne) {
                                    core.setRepeat(!core.repeatOne)
                                    AppModel.shared.showToast(core.repeatOne ? "循环播放：开" : "循环播放：关")
                                    scheduleHide()
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.bottom, 8)
            }

            // 左侧弹幕开关
            HStack {
                VStack {
                    Spacer()
                    Icon(name: core.showDanmaku ? "ic_control_danmaku_on" : "ic_control_danmaku_off", size: 22, tint: .white)
                        .frame(width: 42, height: 42)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                        .contentShape(Circle())
                        .onTapGesture {
                            core.toggleDanmakuShow()
                            showControls()
                        }
                    Spacer()
                }
                Spacer()
            }
            .padding(.leading, 10)

            // 中间播放/暂停
            Icon(name: core.mpv.paused ? "ic_op_play" : "ic_op_pause", size: 28, tint: .white)
                .frame(width: 58, height: 58)
                .background(Color.white.opacity(0.12))
                .clipShape(Circle())
                .contentShape(Circle())
                .onTapGesture { core.mpv.togglePause(); scheduleHide() }

            // 右侧 锁 / 旋转
            HStack {
                Spacer()
                VStack(spacing: 0) {
                    Icon(name: locked ? "ic_control_lock_on" : "ic_control_lock_off", size: 26, tint: .white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            locked = true
                            controlsVisible = false
                        }
                    Icon(name: "ic_control_rotate", size: 26, tint: .white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                        .onTapGesture { rotateToggle() }
                }
                .padding(.trailing, 8)
            }
        }
    }

    private func playerIconButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Icon(name: icon, size: 22, tint: .white)
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
            .onTapGesture {
                scheduleHide()
                action()
            }
    }

    private func pipButton() -> some View {
        Image(systemName: core.pipActive ? "pip.exit" : "pip.enter")
            .font(.system(size: 19, weight: .medium))
            .foregroundColor(.white)
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
            .onTapGesture {
                scheduleHide()
                core.togglePiP()
            }
    }

    private func actionText(_ text: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(active ? Color(hex: 0x06A7FF) : Color.white.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
            .onTapGesture {
                scheduleHide()
                action()
            }
    }

    // MARK: - 进度条

    private var seekBar: some View {
        GeometryReader { geo in
            let dur = max(0.1, core.mpv.duration)
            // 1.2.38: 拖动时圆圈/蓝条跟手指走（之前读 mpv.position — seek 要松手才发生 → 圈不动）
            let pos = min(max(0, seeking ? dragSeekTarget : core.mpv.position), dur)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(height: 3)
                Capsule().fill(Color(hex: 0x06A7FF))
                    .frame(width: max(0, geo.size.width * CGFloat(pos / dur)), height: 3)
                Circle().fill(Color.white)
                    .frame(width: 12, height: 12)
                    .offset(x: max(0, geo.size.width * CGFloat(pos / dur) - 6))
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let frac = min(max(0, v.location.x / geo.size.width), 1)
                        seeking = true
                        dragSeekTarget = Double(frac) * dur
                        widget = .seek
                        widgetText = timeStr(dragSeekTarget)
                    }
                    .onEnded { _ in
                        core.seekWithRecover(dragSeekTarget)
                        seeking = false
                        widget = nil
                        scheduleHide()
                    }
            )
        }
        .frame(height: 24)
    }

    private func timeStr(_ t: Double) -> String {
        let s = Int(max(0, t))
        if s >= 3600 { return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: - 手势

    private func dragGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { v in
                guard !locked, sheet == nil else { return }
                let dx = v.translation.width
                let dy = v.translation.height
                if widget == nil {
                    // 判定手势类型
                    if abs(dx) > abs(dy) {
                        dragStartPos = core.mpv.position
                        widget = .seek
                    } else {
                        let x = v.startLocation.x
                        if x < size.width / 3 {
                            dragStartBright = Double(currentBrightness())
                            widget = .bright
                        } else if x > size.width * 2 / 3 {
                            dragStartVol = Double(SystemVolume.shared.current) * 100
                            widget = .volume
                        } else {
                            widget = .episode
                        }
                    }
                }
                switch widget {
                case .seek:
                    let dur = core.mpv.duration
                    let target = min(max(0, dragStartPos + Double(dx / max(1, size.width)) * dur * 0.5), dur)
                    dragSeekTarget = target
                    widgetText = timeStr(target)
                case .bright:
                    // 1.2.37: 灵敏度 1.5→0.8（整屏高度划完 ≈ 80%），并走 windowScene.screen（LC 兼容）
                    let b = min(max(0, dragStartBright + Double(-dy / max(1, size.height)) * 0.8), 1.0)
                    setSystemBrightness(CGFloat(b))
                    widgetText = "亮度 \(Int(b * 100))%"
                case .volume:
                    // 1.2.37: 灵敏度 100→70，改的是系统音量（MPVolumeView），不是 mpv 内部音量
                    let vol = min(max(0, dragStartVol + Double(-dy / max(1, size.height)) * 70), 100)
                    SystemVolume.shared.set(Float(vol / 100.0))
                    widgetText = "音量 \(Int(vol))%"
                case .episode:
                    widgetText = dy < 0 ? "下一个 ⏭" : "上一个 ⏮"
                default:
                    break
                }
            }
            .onEnded { v in
                guard !locked, sheet == nil else { return }
                let w = widget
                widget = nil
                switch w {
                case .seek:
                    core.mpv.seek(to: dragSeekTarget)
                    scheduleHide()
                case .episode:
                    if v.translation.height < -60 { core.next() }
                    else if v.translation.height > 60 { core.prev() }
                default:
                    scheduleHide()
                }
            }
    }

    private func startHoldSpeed() {
        guard !locked, sheet == nil, !holdingSpeed else { return }
        holdingSpeed = true
        savedSpeed = core.mpv.speed
        core.mpv.setSpeed(3.0)
        widget = .speed
        widgetText = "3.0 倍速播放中"
    }

    private func endHoldSpeed() {
        guard holdingSpeed else { return }
        holdingSpeed = false
        core.mpv.setSpeed(savedSpeed)
        widget = nil
    }

    private func widgetIcon(_ w: PlayerWidget) -> String {
        switch w {
        case .seek: return "ic_widget_rewind"
        case .bright: return "ic_widget_bright_medium"
        case .volume: return "ic_widget_volume_medium"
        case .episode: return "ic_widget_forward"
        default: return "ic_control_info"
        }
    }

    // MARK: - 旋转

    private func currentOrientation() -> UIInterfaceOrientation {
        for sc in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            let o = sc.effectiveGeometry.interfaceOrientation
            if o != .unknown { return o }
        }
        return .portrait
    }

    private func rotateToggle() {
        if fakeLandscape {
            // 假横屏（LC）→ 回竖屏
            fakeLandscape = false
            forceOrientation(.portrait)
            scheduleHide()
            return
        }
        let cur = currentOrientation()
        let land = (cur == .landscapeLeft || cur == .landscapeRight)
        if land {
            forceOrientation(.portrait)
            scheduleHide()
            return
        }
        // 横屏用双侧 .landscape：LiveContainer 里单侧 landscapeRight 容易被掰回
        forceOrientation(.landscape)
        // 系统没转过去（LC 里 requestGeometryUpdate 无效且无报错）→ 先试 UIDevice hack，再不行 UI 自转兜底
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !fakeLandscape && currentOrientation() == .portrait {
                legacyForceOrientation(.landscape)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if !fakeLandscape && currentOrientation() == .portrait {
                        fakeLandscape = true
                        PlayerDiag.log("rotate: system stayed portrait → fakeLandscape")
                    }
                }
            }
        }
        scheduleHide()
    }

    private func forceOrientation(_ mask: UIInterfaceOrientationMask) {
        AppDelegate.orientationMask = mask
        let scenes = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        if scenes.isEmpty { legacyForceOrientation(mask); return }
        for sc in scenes {
            notifyOrientationNeedsUpdate(sc)
            // iOS 16.1+：requestGeometryUpdate 之后还要再 setNeedsUpdateOfSupportedInterfaceOrientations 一次（先后各来一次）
            // errorHandler 只在失败时被调用（参数非可选）→ 失败走老式 UIDevice 兜底
            sc.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { err in
                PlayerDiag.log("geom err(\(mask.rawValue)): \(err.localizedDescription)")
                legacyForceOrientation(mask)
            }
            notifyOrientationNeedsUpdate(sc)
        }
    }

    private func notifyOrientationNeedsUpdate(_ sc: UIWindowScene) {
        for w in sc.windows {
            var vc: UIViewController? = w.rootViewController
            while let v = vc {
                v.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = v.presentedViewController
            }
        }
    }

    /// LiveContainer 等容器环境 requestGeometryUpdate 不生效时的老式兜底（UIDevice 方向 hack）
    private func legacyForceOrientation(_ mask: UIInterfaceOrientationMask) {
        let want: UIInterfaceOrientation = (mask == .portrait) ? .portrait : .landscapeRight
        UIDevice.current.setValue(want.rawValue, forKey: "orientation")
        UIViewController.attemptRotationToDeviceOrientation()
    }

    // MARK: - 系统亮度（LC 兼容：走 windowScene.screen，UIScreen.main 兜底）

    private func currentBrightness() -> CGFloat {
        for sc in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            return sc.screen.brightness
        }
        return UIScreen.main.brightness
    }

    private func setSystemBrightness(_ b: CGFloat) {
        for sc in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            sc.screen.brightness = b
        }
        UIScreen.main.brightness = b
    }

    // MARK: - 弹层

    private func openSheet(_ s: PlayerSheet) {
        controlsVisible = false
        sheet = s
    }

    @ViewBuilder
    private func playerSheet(_ s: PlayerSheet, _ size: CGSize) -> some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
                .onTapGesture { sheet = nil }
            Group {
                switch s {
                case .speed: SpeedSheet(core: core)
                case .track(let tab): TrackSheet(core: core, tab: tab, subPicker: $subFilePicker)
                case .info: InfoSheet(core: core)
                case .setting: PlayerSettingSheet(core: core, openQuick: { sheet = .danmakuQuick })
                case .danmakuSearch: DanmakuSearchSheet(core: core, openQuick: { sheet = .danmakuQuick })
                case .danmakuQuick: DanmakuQuickSheet()
                case .cast: CastSheet(core: core)
                }
            }
            .frame(maxWidth: 420)
        }
    }
}

// MARK: - 深色弹层通用

struct DarkSheet<Content: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                HStack {
                    Spacer()
                    Text("✕")
                        .font(.system(size: 15))
                        .foregroundColor(Color.white.opacity(0.7))
                        .padding(12)
                        .contentShape(Rectangle())
                        .onTapGesture { onClose() }
                }
            }
            .frame(height: 46)
            content()
        }
        .padding(.bottom, 14)
        .background(Color(hex: 0x1C1D22))
        .cornerRadius(16)
        .padding(.horizontal, 24)
    }
}

// MARK: - 倍速弹层

struct SpeedSheet: View {
    @ObservedObject var core: PlayerCore
    @State private var value: Double = 1.0

    private let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]

    var body: some View {
        DarkSheet(title: "倍速设置", onClose: { close() }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("播放速度")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Text(String(format: "%.2fx", value))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                Slider(value: $value, in: 0.25...4.0, step: 0.05)
                    .tint(Color(hex: 0x06A7FF))
                    .padding(.horizontal, 18)
                    .onChange(of: value) { v in
                        core.mpv.setSpeed(v)
                    }
                Text("快速选择")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(presets, id: \.self) { p in
                        Text(SpeedSheet.fmt(p))
                            .font(.system(size: 13, weight: abs(value - p) < 0.01 ? .bold : .regular))
                            .foregroundColor(abs(value - p) < 0.01 ? Color(hex: 0x06A7FF) : .white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(Color.white.opacity(abs(value - p) < 0.01 ? 0.18 : 0.08))
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                value = p
                                core.mpv.setSpeed(p)
                            }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                HStack(spacing: 10) {
                    Text("重置")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(20)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            value = 1.0
                            core.mpv.setSpeed(1.0)
                        }
                    Text("完成")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color(hex: 0x06A7FF))
                        .cornerRadius(20)
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
        }
        .onAppear { value = core.mpv.speed }
    }

    static func fmt(_ p: Double) -> String {
        var s = String(format: "%.2f", p)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + "x"
    }

    private func close() {
        AppModel.shared.showToast("倍速 " + SpeedSheet.fmt(value))
        NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
    }
}

extension Notification.Name {
    static let playerCloseSheet = Notification.Name("playerCloseSheet")
}

// MARK: - 轨道弹层（字幕 / 音轨 / 视轨）

struct TrackSheet: View {
    @ObservedObject var core: PlayerCore
    @State var tab: Int
    @Binding var subPicker: Bool

    var body: some View {
        DarkSheet(title: "轨道", onClose: { close() }) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    tabChip("字幕", 0)
                    tabChip("音轨", 1)
                    tabChip("视轨", 2)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        if tab == 0 {
                            row("关闭字幕", selected: core.mpv.curSid < 0 || core.mpv.curSid == 0) {
                                core.mpv.setSid(-1)
                                close()
                            }
                            ForEach(core.mpv.subTracks) { t in
                                row(t.label, selected: core.mpv.curSid == t.id) {
                                    core.mpv.setSid(t.id)
                                    close()
                                }
                            }
                            row("外挂字幕…", selected: false) {
                                subPicker = true
                                close()
                            }
                        } else if tab == 1 {
                            ForEach(core.mpv.audioTracks) { t in
                                row(t.label, selected: core.mpv.curAid == t.id) {
                                    core.mpv.setAid(t.id)
                                    close()
                                }
                            }
                            if core.mpv.audioTracks.isEmpty {
                                Text("没有音轨信息")
                                    .font(.system(size: 13))
                                    .foregroundColor(.white.opacity(0.6))
                                    .padding(.vertical, 14)
                            }
                        } else {
                            ForEach(core.mpv.videoTracks) { t in
                                row(t.label, selected: core.mpv.curVid == t.id) {
                                    core.mpv.setVid(t.id)
                                    close()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private func tabChip(_ name: String, _ idx: Int) -> some View {
        Text(name)
            .font(.system(size: 13, weight: tab == idx ? .bold : .regular))
            .foregroundColor(tab == idx ? Color(hex: 0x06A7FF) : .white.opacity(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(Color.white.opacity(tab == idx ? 0.16 : 0.06))
            .cornerRadius(8)
            .contentShape(Rectangle())
            .onTapGesture { tab = idx }
    }

    private func row(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Text(text)
                .font(.system(size: 14, weight: selected ? .bold : .regular))
                .foregroundColor(selected ? Color(hex: 0x06A7FF) : .white)
                .lineLimit(1)
            Spacer()
            if selected {
                Text("✓")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(hex: 0x06A7FF))
            }
        }
        .frame(height: 42)
        .contentShape(Rectangle())
        .onTapGesture { action() }
    }

    private func close() {
        NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
    }
}

// MARK: - 播放设置弹层（画面比例 / 解码 / 弹幕设置）

struct PlayerSettingSheet: View {
    @ObservedObject var core: PlayerCore
    let openQuick: () -> Void
    @State private var scaleMode = 0
    @State private var hwdec = true

    private let scaleNames = ["原始", "16:9", "4:3", "填充", "裁剪"]

    var body: some View {
        DarkSheet(title: "播放设置", onClose: {
            NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
        }) {
            VStack(alignment: .leading, spacing: 0) {
                Text("画面比例")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(0..<5, id: \.self) { i in
                        Text(scaleNames[i])
                            .font(.system(size: 13, weight: scaleMode == i ? .bold : .regular))
                            .foregroundColor(scaleMode == i ? Color(hex: 0x06A7FF) : .white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(Color.white.opacity(scaleMode == i ? 0.18 : 0.08))
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                scaleMode = i
                                core.scaleMode = i
                                core.mpv.setScaleMode(i)
                            }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                HStack {
                    Text("硬解（VideoToolbox）")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Toggle("", isOn: $hwdec)
                        .labelsHidden()
                        .tint(Color(hex: 0x06A7FF))
                        .onChange(of: hwdec) { v in core.mpv.setHwdec(v) }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                HStack {
                    Text("弹幕设置")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { openQuick() }
                        }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
            }
            .padding(.bottom, 4)
        }
        .onAppear {
            scaleMode = core.scaleMode
            hwdec = !(core.mpv.hwdecCurrent == "no")
        }
    }
}

// MARK: - 信息弹层

struct InfoSheet: View {
    @ObservedObject var core: PlayerCore

    var body: some View {
        DarkSheet(title: "信息", onClose: {
            NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
        }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    info("标题", core.currentTitle)
                    info("地址", core.currentAddress)
                    info("位置 / 时长", String(format: "%.0f / %.0f 秒", core.mpv.position, core.mpv.duration))
                    info("速度", String(format: "%.2fx", core.mpv.speed))
                    info("解码", core.mpv.hwdecCurrent.isEmpty ? "—" : core.mpv.hwdecCurrent)
                    info("视频编码", core.mpv.videoCodec.isEmpty ? "—" : core.mpv.videoCodec)
                    info("分辨率", core.mpv.videoW > 0 ? "\(core.mpv.videoW)x\(core.mpv.videoH)" : "—")
                    info("帧率", core.mpv.fps > 0 ? String(format: "%.3f", core.mpv.fps) : "—")
                    info("缓存", String(format: "%.1f 秒", core.mpv.cacheSecs))
                    Text("分享诊断日志")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                        .padding(.top, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { PlayerDiag.share() }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 300)
        }
    }

    private func info(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(k)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.55))
                .frame(width: 88, alignment: .leading)
            Text(v)
                .font(.system(size: 12))
                .foregroundColor(.white)
                .lineLimit(3)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 弹幕搜索弹层

struct DanmakuSearchSheet: View {
    @ObservedObject var core: PlayerCore
    let openQuick: () -> Void
    @State private var keyword = ""
    @State private var episode = ""
    @State private var searchedOnce = false

    var body: some View {
        DarkSheet(title: "选择弹幕", onClose: { close() }) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("关键字…", text: $keyword)
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(Color.white.opacity(0.1))
                        .cornerRadius(8)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .onSubmit { doSearch() }
                    Text("搜索")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Color(hex: 0x06A7FF))
                        .cornerRadius(8)
                        .contentShape(Rectangle())
                        .onTapGesture { doSearch() }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                if core.searching {
                    ProgressView().tint(.white).padding(.top, 16)
                    Text("搜索中…")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                        .padding(.top, 6)
                } else if let e = core.searchError {
                    Text(e)
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                        .padding(.top, 14)
                } else if core.candidates.isEmpty {
                    Text("输入片名后点「搜索」（弹幕来自内置引擎 127.0.0.1:9322）")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(core.candidates, id: \.url) { c in
                            HStack(spacing: 0) {
                                Text(c.displayName)
                                    .font(.system(size: 13, weight: c.selected ? .bold : .regular))
                                    .foregroundColor(c.selected ? Color(hex: 0x06A7FF) : .white)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                if c.selected { Text("✓").foregroundColor(Color(hex: 0x06A7FF)) }
                            }
                            .frame(height: 40)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                core.selectDanmaku(c)
                                close()
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .frame(maxHeight: 220)
                HStack {
                    Spacer()
                    Text("弹幕设置")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { openQuick() }
                        }
                }
                .padding(.horizontal, 18)
            }
        }
        .onAppear {
            let parsed = DanmakuMatcher.parse(core.currentTitle)
            keyword = parsed.name
            episode = parsed.episode
            if !searchedOnce {
                searchedOnce = true
            }
        }
    }

    private func doSearch() {
        core.searchDanmaku(keyword, episode)
    }

    private func close() {
        NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
    }
}

// MARK: - 弹幕快捷设置（B站式）

struct DanmakuQuickSheet: View {
    @State private var show = DanmakuSettings.isShow
    @State private var scale: Double = Double(DanmakuSettings.textScale)
    @State private var alpha: Double = Double(1.0 - DanmakuSettings.transparency)
    @State private var durationSec: Double = Double(DanmakuSettings.durationMs) / 1000.0
    @State private var area: Double = Double(DanmakuSettings.scrollAreaRatio)
    @State private var showScroll = DanmakuSettings.showScroll
    @State private var showTop = DanmakuSettings.showTop
    @State private var showBottom = DanmakuSettings.showBottom
    @State private var maxOn: Double = Double(DanmakuSettings.maxOnScreen)
    @State private var scrollLines: Double = Double(DanmakuSettings.maxScrollLines)
    @State private var lineGap: Double = Double(DanmakuSettings.lineSpacing)

    var body: some View {
        DarkSheet(title: "弹幕设置", onClose: {
            NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
        }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    toggleRow("弹幕开关", $show) { v in
                        DanmakuSettings.putShow(v)
                    }
                    sliderRow("字号", String(format: "%.1fx", scale), $scale, 0.5...3.0) { v in
                        DanmakuSettings.putTextScale(Float(v))
                    }
                    sliderRow("不透明度", String(format: "%.0f%%", alpha * 100), $alpha, 0.1...1.0) { v in
                        DanmakuSettings.putTransparency(Float(1.0 - v))
                    }
                    sliderRow("滚动时间", String(format: "%.0f 秒", durationSec), $durationSec, 3...15) { v in
                        DanmakuSettings.putDurationMs(Int64(v * 1000))
                    }
                    sliderRow("显示区域", String(format: "%.0f%%", area * 100), $area, 0.1...1.0) { v in
                        DanmakuSettings.putScrollAreaRatio(Float(v))
                    }
                    // 密度（1.2.37 新增：用户反馈弹幕太密叠一起 + 设置缺密度项；画布现在没空行会丢弹幕不再叠）
                    sliderRow("同屏上限", "\(Int(maxOn)) 条", $maxOn, 10...300) { v in
                        DanmakuSettings.putMaxOnScreen(Int(v))
                    }
                    sliderRow("滚动行数", scrollLines < 0.5 ? "自动" : "\(Int(scrollLines)) 行", $scrollLines, 0...20) { v in
                        DanmakuSettings.putMaxScrollLines(Int(v))
                    }
                    sliderRow("行距", String(format: "%.1f", lineGap), $lineGap, 1.0...2.0) { v in
                        DanmakuSettings.putLineSpacing(Float(v))
                    }
                    toggleRow("滚动弹幕", $showScroll) { v in DanmakuSettings.putShowScroll(v) }
                    toggleRow("顶部固定", $showTop) { v in DanmakuSettings.putShowTop(v) }
                    toggleRow("底部固定", $showBottom) { v in DanmakuSettings.putShowBottom(v) }
                    HStack {
                        Text("重置")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: 0x06A7FF))
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                DanmakuSettings.resetAppearance()
                                DanmakuSettings.resetTiming()
                                DanmakuSettings.resetDensity()
                                show = DanmakuSettings.isShow
                                scale = Double(DanmakuSettings.textScale)
                                alpha = Double(1.0 - DanmakuSettings.transparency)
                                durationSec = Double(DanmakuSettings.durationMs) / 1000.0
                                area = Double(DanmakuSettings.scrollAreaRatio)
                                maxOn = Double(DanmakuSettings.maxOnScreen)
                                scrollLines = Double(DanmakuSettings.maxScrollLines)
                                lineGap = Double(DanmakuSettings.lineSpacing)
                                showScroll = DanmakuSettings.showScroll
                                showTop = DanmakuSettings.showTop
                                showBottom = DanmakuSettings.showBottom
                            }
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 320)
        }
    }

    private func toggleRow(_ name: String, _ binding: Binding<Bool>, _ onSet: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(name)
                .font(.system(size: 14))
                .foregroundColor(.white)
            Spacer()
            Toggle("", isOn: binding)
                .labelsHidden()
                .tint(Color(hex: 0x06A7FF))
                .onChange(of: binding.wrappedValue) { v in onSet(v) }
        }
    }

    private func sliderRow(_ name: String, _ valueText: String, _ binding: Binding<Double>,
                           _ range: ClosedRange<Double>, _ onSet: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
                Text(valueText)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
            }
            Slider(value: binding, in: range)
                .tint(Color(hex: 0x06A7FF))
                .onChange(of: binding.wrappedValue) { v in onSet(v) }
        }
    }
}

// MARK: - 投屏弹层（DLNA）

struct CastSheet: View {
    @ObservedObject var core: PlayerCore
    @ObservedObject var cast = CastManager.shared
    @State private var manualIP = ""

    var body: some View {
        DarkSheet(title: "投屏", onClose: { close() }) {
            VStack(alignment: .leading, spacing: 0) {
                if let name = cast.castingName {
                    HStack {
                        Icon(name: "ic_control_cast", size: 16, tint: Color(hex: 0x06A7FF))
                        Text("正在投屏到 \(name)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: 0x06A7FF))
                            .lineLimit(1)
                        Spacer()
                        Text("停止")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color.white.opacity(0.12))
                            .cornerRadius(15)
                            .contentShape(Rectangle())
                            .onTapGesture { core.stopCast(); close() }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }
                HStack {
                    Text("选择电视（需和手机同一 Wi-Fi）")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                    Spacer()
                    Text(cast.discovering ? "搜索中…" : "重新搜索")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color(hex: 0x06A7FF))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if !cast.discovering { cast.discover() }
                        }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
                // 手动添加（1.2.37：SSDP 组播搜不到时用；电视 IP 可在路由器/电视网络设置里看）
                HStack(spacing: 8) {
                    TextField("电视 IP（如 192.168.0.120）", text: $manualIP)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(Color.white.opacity(0.1))
                        .cornerRadius(8)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.numbersAndPunctuation)
                    Text("添加")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Color(hex: 0x06A7FF))
                        .cornerRadius(8)
                        .contentShape(Rectangle())
                        .onTapGesture { cast.addManual(manualIP) }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
                if cast.discovering {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("正在搜索局域网内的电视…")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                } else if cast.devices.isEmpty {
                    Text("未发现可投屏设备。\n请确认手机和电视在同一 Wi-Fi；搜不到可直接在上方输入电视 IP 手动添加。\n（若输入 IP 也失败：设置→隐私与安全性→本地网络 里给本 App 开权限）")
                        .font(.system(size: 12))
                        .foregroundColor(.orange.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(cast.devices) { d in
                            HStack(spacing: 8) {
                                Image(systemName: "tv")
                                    .font(.system(size: 15))
                                    .foregroundColor(Color(hex: 0x06A7FF))
                                Text(d.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Spacer()
                                if cast.castingName == d.name {
                                    Text("投屏中").font(.system(size: 11)).foregroundColor(Color(hex: 0x06A7FF))
                                }
                            }
                            .frame(height: 42)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                core.startCast(d)
                                close()
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .frame(maxHeight: 220)
            }
            .padding(.bottom, 6)
        }
        .onAppear {
            if cast.devices.isEmpty && !cast.discovering { cast.discover() }
        }
    }

    private func close() {
        NotificationCenter.default.post(name: .playerCloseSheet, object: nil)
    }
}

// MARK: - 播放器诊断日志（Documents/player_diag.log）

enum PlayerDiag {
    static func log(_ s: String) {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = d.appendingPathComponent("player_diag.log")
        let line = "\(Int(Date().timeIntervalSince1970)) \(s)\n"
        if let h = try? FileHandle(forWritingTo: f) {
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8) ?? Data())
            try? h.close()
        } else {
            try? line.write(to: f, atomically: true, encoding: .utf8)
        }
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("player_diag.log")
    }

    /// 1.2.43: 弹系统分享面板把 player_diag.log 导出（诊断 seek 卡住等问题）
    static func share() {
        let f = fileURL
        if !FileManager.default.fileExists(atPath: f.path) {
            try? "".write(to: f, atomically: true, encoding: .utf8)
        }
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            while let p = top.presentedViewController { top = p }
            let vc = UIActivityViewController(activityItems: [f], applicationActivities: nil)
            top.present(vc, animated: true)
        }
    }
}
