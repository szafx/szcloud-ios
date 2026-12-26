import SwiftUI
import AVFoundation
import UIKit
import MPVKit

/// 轨道（audio / sub / video）
struct MPVTrack: Identifiable, Hashable {
    let id: Int
    let title: String
    let lang: String
    let codec: String
    let external: Bool
    let selected: Bool

    var label: String {
        var s: String
        if !title.isEmpty { s = title }
        else if !lang.isEmpty { s = lang }
        else { s = "轨道 \(id)" }
        if !codec.isEmpty { s += " · \(codec)" }
        if external { s += " · 外挂" }
        return s
    }
}

/// mpv 播放控制器（MPVKit vo=avfoundation；参考家庭网盘 MPVLayerRenderer 精简移植）
final class MPVController: ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "mpv.core")
    private static let qKey = DispatchSpecificKey<Bool>()
    private var lastProgressAt: CFAbsoluteTime = 0

    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var paused: Bool = true
    @Published var speed: Double = 1.0
    @Published var volume: Int = 100
    @Published var cacheSecs: Double = 0
    @Published var buffering: Bool = false
    @Published var fileLoaded = false
    @Published var eofCount = 0
    @Published var videoW: Int64 = 0
    @Published var videoH: Int64 = 0
    @Published var fps: Double = 0
    @Published var videoCodec: String = ""
    @Published var hwdecCurrent: String = ""
    @Published var audioTracks: [MPVTrack] = []
    @Published var subTracks: [MPVTrack] = []
    @Published var videoTracks: [MPVTrack] = []
    @Published var curAid: Int = 0
    @Published var curSid: Int = 0
    @Published var curVid: Int = 0
    @Published var starting: Bool = false

    init() {
        queue.setSpecific(key: MPVController.qKey, value: true)
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback)
        try? s.setActive(true)
    }

    deinit {
        stop()
    }

    // MARK: - 启动

    func start() {
        guard mpv == nil else { return }
        guard let handle = mpv_create() else { return }
        mpv = handle
        // 1.2.43: warn 级日志写 player_diag.log（seek 卡住诊断用；原先 "no" 全关）
        _ = mpv_request_log_messages(handle, "warn")

        let layerPtr = Int64(Int(bitPattern: Unmanaged.passUnretained(displayLayer).toOpaque()))
        var wid = layerPtr
        _ = mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)
        _ = mpv_set_option_string(handle, "vo", "avfoundation")
        _ = mpv_set_option_string(handle, "avfoundation-composite-osd", "yes")
        _ = mpv_set_option_string(handle, "hwdec", "videotoolbox")
        _ = mpv_set_option_string(handle, "hwdec-codecs", "all")
        _ = mpv_set_option_string(handle, "hwdec-software-fallback", "yes")
        _ = mpv_set_option_string(handle, "sub-scale-with-window", "no")
        _ = mpv_set_option_string(handle, "sub-use-margins", "no")
        _ = mpv_set_option_string(handle, "subs-match-os-language", "yes")
        _ = mpv_set_option_string(handle, "subs-fallback", "yes")
        _ = mpv_set_option_string(handle, "user-agent", BaiduApi.UA_DL)
        _ = mpv_set_option_string(handle, "network-timeout", "30")
        _ = mpv_set_option_string(handle, "demuxer-max-bytes", "128MiB")
        _ = mpv_set_option_string(handle, "demuxer-readahead-secs", "30")

        let st = mpv_initialize(handle)
        if st < 0 {
            mpv = nil
            return
        }

        let props: [(String, mpv_format)] = [
            ("duration", MPV_FORMAT_DOUBLE),
            ("time-pos", MPV_FORMAT_DOUBLE),
            ("pause", MPV_FORMAT_FLAG),
            ("demuxer-cache-duration", MPV_FORMAT_DOUBLE),
            ("paused-for-cache", MPV_FORMAT_FLAG),
            ("speed", MPV_FORMAT_DOUBLE),
            ("volume", MPV_FORMAT_DOUBLE),
            ("track-list/count", MPV_FORMAT_INT64),
            ("video-params/w", MPV_FORMAT_INT64),
            ("video-params/h", MPV_FORMAT_INT64),
            ("container-fps", MPV_FORMAT_DOUBLE),
            ("video-codec", MPV_FORMAT_STRING),
            ("hwdec-current", MPV_FORMAT_STRING),
            ("aid", MPV_FORMAT_INT64),
            ("sid", MPV_FORMAT_INT64),
            ("vid", MPV_FORMAT_INT64),
        ]
        for (name, fmt) in props {
            mpv_observe_property(handle, 0, name, fmt)
        }
        mpv_set_wakeup_callback(handle, { ctx in
            guard let ctx = ctx else { return }
            let inst = Unmanaged<MPVController>.fromOpaque(ctx).takeUnretainedValue()
            inst.wake()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    // MARK: - 事件循环

    private func wake() {
        queue.async { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            while let evp = mpv_wait_event(handle, 0) {
                let ev = evp.pointee
                if ev.event_id == MPV_EVENT_NONE { break }
                self.handleEvent(ev)
                if ev.event_id == MPV_EVENT_SHUTDOWN { break }
            }
        }
    }

    private func handleEvent(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_FILE_LOADED:
            refreshTracks()
            DispatchQueue.main.async {
                self.fileLoaded = true
                self.starting = false
            }
        case MPV_EVENT_PROPERTY_CHANGE:
            if let p = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee.name {
                refreshProperty(String(cString: p))
            }
        case MPV_EVENT_END_FILE:
            if let p = event.data?.assumingMemoryBound(to: mpv_event_end_file.self),
               p.pointee.reason == MPV_END_FILE_REASON_EOF {
                DispatchQueue.main.async { self.eofCount &+= 1 }
            } else if let p = event.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
                PlayerDiag.log("mpv end_file reason=\(p.pointee.reason.rawValue) err=\(p.pointee.error)")
            }
        case MPV_EVENT_LOG_MESSAGE:
            if let p = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                let m = p.pointee
                let lvl = m.level != nil ? String(cString: m.level) : ""
                let pre = m.prefix != nil ? String(cString: m.prefix) : ""
                let txt = m.text != nil ? String(cString: m.text) : ""
                PlayerDiag.log("[mpv \(lvl) \(pre)] " + txt.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        default:
            break
        }
    }

    private func refreshProperty(_ name: String) {
        guard let handle = mpv else { return }
        switch name {
        case "duration":
            var v = 0.0
            if getDouble(handle, name, &v) { DispatchQueue.main.async { self.duration = v } }
        case "time-pos":
            var v = 0.0
            if getDouble(handle, name, &v) {
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastProgressAt >= 0.25 || buffering {
                    lastProgressAt = now
                    DispatchQueue.main.async { self.position = v }
                }
            }
        case "pause":
            var f: Int32 = 0
            if getFlag(handle, name, &f) { DispatchQueue.main.async { self.paused = f != 0 } }
        case "demuxer-cache-duration":
            var v = 0.0
            if getDouble(handle, name, &v) { DispatchQueue.main.async { self.cacheSecs = v } }
        case "paused-for-cache":
            var f: Int32 = 0
            if getFlag(handle, name, &f) { DispatchQueue.main.async { self.buffering = f != 0 } }
        case "speed":
            var v = 0.0
            if getDouble(handle, name, &v) { DispatchQueue.main.async { self.speed = v } }
        case "volume":
            var v = 0.0
            if getDouble(handle, name, &v) { DispatchQueue.main.async { self.volume = Int(v) } }
        case "track-list/count":
            refreshTracks()
        case "video-params/w":
            var v: Int64 = 0
            if getI64(handle, name, &v) { DispatchQueue.main.async { self.videoW = v } }
        case "video-params/h":
            var v: Int64 = 0
            if getI64(handle, name, &v) { DispatchQueue.main.async { self.videoH = v } }
        case "container-fps":
            var v = 0.0
            if getDouble(handle, name, &v) { DispatchQueue.main.async { self.fps = v } }
        case "video-codec":
            if let s = getString(handle, name) { DispatchQueue.main.async { self.videoCodec = s } }
        case "hwdec-current":
            if let s = getString(handle, name) { DispatchQueue.main.async { self.hwdecCurrent = s } }
        case "aid":
            var v: Int64 = 0
            if getI64(handle, name, &v) { DispatchQueue.main.async { self.curAid = Int(v) } }
        case "sid":
            var v: Int64 = 0
            if getI64(handle, name, &v) { DispatchQueue.main.async { self.curSid = Int(v) } }
        case "vid":
            var v: Int64 = 0
            if getI64(handle, name, &v) { DispatchQueue.main.async { self.curVid = Int(v) } }
        default:
            break
        }
    }

    private func refreshTracks() {
        guard let handle = mpv else { return }
        var count: Int64 = 0
        _ = getI64(handle, "track-list/count", &count)
        var audio: [MPVTrack] = []
        var subs: [MPVTrack] = []
        var video: [MPVTrack] = []
        let n = Int(max(0, min(64, count)))
        for i in 0..<n {
            let type = getString(handle, "track-list/\(i)/type") ?? ""
            var id: Int64 = 0
            _ = getI64(handle, "track-list/\(i)/id", &id)
            let title = getString(handle, "track-list/\(i)/title") ?? ""
            let lang = getString(handle, "track-list/\(i)/lang") ?? ""
            let codec = getString(handle, "track-list/\(i)/codec") ?? ""
            var ext: Int32 = 0
            _ = getFlag(handle, "track-list/\(i)/external", &ext)
            var sel: Int32 = 0
            _ = getFlag(handle, "track-list/\(i)/selected", &sel)
            let t = MPVTrack(id: Int(id), title: title, lang: lang, codec: codec,
                             external: ext != 0, selected: sel != 0)
            switch type {
            case "audio": audio.append(t)
            case "sub": subs.append(t)
            case "video": video.append(t)
            default: break
            }
        }
        DispatchQueue.main.async {
            self.audioTracks = audio
            self.subTracks = subs
            self.videoTracks = video
        }
    }

    // MARK: - 属性取值助手（在 queue 上调用）

    @discardableResult
    private func getDouble(_ handle: OpaquePointer, _ name: String, _ value: inout Double) -> Bool {
        withUnsafeMutablePointer(to: &value) { p in
            mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, p)
        } >= 0
    }

    @discardableResult
    private func getI64(_ handle: OpaquePointer, _ name: String, _ value: inout Int64) -> Bool {
        withUnsafeMutablePointer(to: &value) { p in
            mpv_get_property(handle, name, MPV_FORMAT_INT64, p)
        } >= 0
    }

    @discardableResult
    private func getFlag(_ handle: OpaquePointer, _ name: String, _ value: inout Int32) -> Bool {
        withUnsafeMutablePointer(to: &value) { p in
            mpv_get_property(handle, name, MPV_FORMAT_FLAG, p)
        } >= 0
    }

    private func getString(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let c = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private func commandSync(_ handle: OpaquePointer, _ args: [String]) -> Int32 {
        if args.isEmpty { return -1 }
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cStrings.append(nil)
        defer { for p in cStrings { if let p = p { free(p) } } }
        return cStrings.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { rp in
                mpv_command(handle, rp)
            }
        }
    }

    private func commandAsync(_ handle: OpaquePointer, _ args: [String]) {
        if args.isEmpty { return }
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cStrings.append(nil)
        defer { for p in cStrings { if let p = p { free(p) } } }
        _ = cStrings.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { rp in
                mpv_command_async(handle, 0, rp)
            }
        }
    }

    private func setProp(_ name: String, _ value: String) {
        if let handle = mpv { _ = mpv_set_property_string(handle, name, value) }
    }

    private func onQueue(_ work: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: MPVController.qKey) == true {
            work()
        } else {
            queue.async(execute: work)
        }
    }

    // MARK: - 对外控制

    func load(_ url: String, headers: [String: String]? = nil, startAt: Double = 0, ua: String? = nil) {
        DispatchQueue.main.async {
            self.fileLoaded = false
            self.starting = true
            self.position = 0
            self.duration = 0
        }
        onQueue { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            if let ua = ua { self.setProp("user-agent", ua) }
            self.setProp("http-header-fields", "")
            if let hs = headers, !hs.isEmpty {
                let s = hs.map { "\($0.key): \($0.value)" }.joined(separator: ",")
                self.setProp("http-header-fields", s)
            }
            self.setProp("start", String(format: "%.2f", max(0, startAt)))
            self.commandSync(handle, ["stop"])
            self.commandAsync(handle, ["loadfile", url])
        }
    }

    func togglePause() {
        onQueue { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            var cur: Int32 = 0
            _ = self.getFlag(handle, "pause", &cur)
            self.setProp("pause", cur != 0 ? "no" : "yes")
        }
    }

    func setPaused(_ p: Bool) {
        onQueue { [weak self] in
            self?.setProp("pause", p ? "yes" : "no")
        }
    }

    func seek(to seconds: Double) {
        let t = max(0, seconds)
        DispatchQueue.main.async { self.position = t }
        onQueue { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            self.commandAsync(handle, ["seek", String(format: "%.3f", t), "absolute"])
        }
    }

    func seekBy(_ delta: Double) {
        onQueue { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            self.commandAsync(handle, ["seek", String(format: "%.1f", delta), "relative"])
        }
    }

    func setSpeed(_ s: Double) {
        onQueue { [weak self] in
            self?.setProp("speed", String(format: "%.2f", s))
        }
    }

    func setAid(_ id: Int) {
        onQueue { [weak self] in
            self?.setProp("aid", id < 0 ? "no" : String(id))
        }
    }

    func setSid(_ id: Int) {
        onQueue { [weak self] in
            self?.setProp("sid", id < 0 ? "no" : String(id))
        }
    }

    func setVid(_ id: Int) {
        onQueue { [weak self] in
            self?.setProp("vid", id < 0 ? "no" : String(id))
        }
    }

    func addSubtitle(_ url: String) {
        onQueue { [weak self] in
            guard let self = self, let handle = self.mpv else { return }
            self.commandAsync(handle, ["sub-add", url, "select"])
        }
    }

    func setHwdec(_ on: Bool) {
        onQueue { [weak self] in
            self?.setProp("hwdec", on ? "videotoolbox" : "no")
        }
    }

    func setVolume(_ v: Int) {
        onQueue { [weak self] in
            self?.setProp("volume", String(max(0, min(130, v))))
        }
    }

    func setLoopFile(_ on: Bool) {
        onQueue { [weak self] in
            self?.setProp("loop-file", on ? "inf" : "no")
        }
    }

    /// 比例：0 原始 / 1 16:9 / 2 4:3 / 3 填充 / 4 裁剪
    func setScaleMode(_ mode: Int) {
        switch mode {
        case 0:
            onQueue { [weak self] in self?.setProp("video-aspect-override", "-1") }
            DispatchQueue.main.async { self.displayLayer.videoGravity = .resizeAspect }
        case 1:
            onQueue { [weak self] in self?.setProp("video-aspect-override", "16:9") }
            DispatchQueue.main.async { self.displayLayer.videoGravity = .resizeAspect }
        case 2:
            onQueue { [weak self] in self?.setProp("video-aspect-override", "4:3") }
            DispatchQueue.main.async { self.displayLayer.videoGravity = .resizeAspect }
        case 3:
            DispatchQueue.main.async { self.displayLayer.videoGravity = .resize }
        case 4:
            DispatchQueue.main.async { self.displayLayer.videoGravity = .resizeAspectFill }
        default:
            break
        }
    }

    func stop() {
        guard let handle = mpv else { return }
        mpv = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        queue.async {
            "quit".withCString { quit in
                var args: [UnsafePointer<CChar>?] = [quit, nil]
                args.withUnsafeMutableBufferPointer { buf in
                    _ = mpv_command(handle, buf.baseAddress)
                }
            }
            var n = 0
            while n < 100, let ev = mpv_wait_event(handle, 0.05)?.pointee {
                if ev.event_id == MPV_EVENT_NONE || ev.event_id == MPV_EVENT_SHUTDOWN { break }
                n += 1
            }
            DispatchQueue.global(qos: .userInitiated).async {
                mpv_terminate_destroy(handle)
            }
        }
        DispatchQueue.main.async { [weak self] in
            if #available(iOS 18.0, *) {
                self?.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            } else {
                self?.displayLayer.flushAndRemoveImage()
            }
        }
    }
}

/// mpv 视频层（AVSampleBufferDisplayLayer 宿主 UIView）
struct MPVVideoView: UIViewRepresentable {
    let controller: MPVController

    func makeUIView(context: Context) -> LayerHostView {
        let v = LayerHostView()
        v.backgroundColor = .black
        v.hostedLayer = controller.displayLayer
        return v
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {}

    final class LayerHostView: UIView {
        var hostedLayer: CALayer? {
            didSet {
                if let l = hostedLayer { layer.addSublayer(l) }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hostedLayer?.frame = bounds
            CATransaction.commit()
        }
    }
}
