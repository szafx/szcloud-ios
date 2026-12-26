import SwiftUI
import MediaPlayer
import AVFoundation

/// 系统音量桥（MPVolumeView 的隐藏 slider）：
/// 音量手势改的是**手机系统音量**而不是 mpv 内部音量
/// （1.2.36 用户在 LC 里反馈：手势调完手机音量没变 → 1.2.37 起走系统音量）。
final class SystemVolume {
    static let shared = SystemVolume()
    private weak var view: MPVolumeView?

    func attach(_ v: MPVolumeView) { view = v }

    /// 当前系统音量 0...1（AVAudioSession 只读 KVO）
    var current: Float { AVAudioSession.sharedInstance().outputVolume }

    /// 设置系统音量 0...1（MPVolumeView 的 UISlider 是公开 API 里唯一入口）
    func set(_ v: Float) {
        let c = max(0, min(1, v))
        DispatchQueue.main.async { [weak self] in
            if let slider = self?.view?.subviews.compactMap({ $0 as? UISlider }).first {
                slider.value = c
            }
        }
    }
}

/// 挂在播放器里的隐藏 MPVolumeView 宿主（要给 slider 一个 window 层级才生效）
struct SystemVolumeBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 120, height: 30))
        v.alpha = 0.001
        v.isUserInteractionEnabled = false
        SystemVolume.shared.attach(v)
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
