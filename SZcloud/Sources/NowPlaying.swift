import Foundation
import MediaPlayer
import UIKit

/// 锁屏「正在播放」信息 + 远程控制（正统后台播放配套：控制中心/锁屏 显示片名与进度条，
/// 响应 播放/暂停/拖动进度）。回调由 PlayerScreen 注入。
final class NowPlaying {
    static let shared = NowPlaying()

    var onPlay: (() -> Void)? = nil
    var onPause: (() -> Void)? = nil
    var onToggle: (() -> Void)? = nil
    var onSeek: ((Double) -> Void)? = nil

    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] _ in
            self?.onPlay?()
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] _ in
            self?.onPause?()
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.onToggle?()
            return .success
        }
        cc.changePlaybackPositionCommand.isEnabled = true
        cc.changePlaybackPositionCommand.addTarget { [weak self] ev in
            if let e = ev as? MPChangePlaybackPositionCommandEvent {
                self?.onSeek?(e.positionTime)
            }
            return .success
        }
    }

    func update(title: String, position: Double, duration: Double, rate: Double) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? "SZcloud" : title,
            MPMediaItemPropertyArtist: "SZcloud",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func stop() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
