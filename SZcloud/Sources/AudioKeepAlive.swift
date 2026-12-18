import Foundation
import AVFoundation

/// 下载期间的静音音频保活（LC/后台不被 iOS 挂起）：
/// - 运行时生成 1 秒 44.1kHz 单声道 16bit 的静音 WAV 循环播放（音量 0）
/// - 不写 MPNowPlayingInfoCenter（锁屏/控制中心不会出现我们的媒体卡片）
/// - mixWithOthers：不打断别的 App 的声音（别的视频照常响）
/// - 自愈：被独占音频会话的 App（视频/来电）打断后，中断结束/看门狗（5s）立刻重新拉起
/// - 只在有下载任务运行时开启，队列空闲即停
final class AudioKeepAlive {
    static let shared = AudioKeepAlive()

    private var player: AVAudioPlayer?
    private var active = false
    private var watchdog: Timer?
    private var observer: NSObjectProtocol?

    private init() {}

    func start() {
        guard !active else { return }
        active = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.ensurePlayer()
            self.ensureSelfHeal()
            self.playIfNeeded()
        }
    }

    func stop() {
        guard active else { return }
        active = false
        DispatchQueue.main.async { [weak self] in
            self?.player?.stop()
            self?.watchdog?.invalidate()
            self?.watchdog = nil
            if let o = self?.observer {
                NotificationCenter.default.removeObserver(o)
                self?.observer = nil
            }
        }
    }

    /// 恢复播放（静音音量 0；被中断/被别的 App 抢了会话时重新激活）
    private func playIfNeeded() {
        guard active else { return }
        if let p = player, !p.isPlaying {
            try? AVAudioSession.sharedInstance().setActive(true)
            p.volume = 0
            p.play()
        }
    }

    private func ensureSelfHeal() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] _ in
                // 中断结束（或过程中）：只要还在保活就把它拉回来
                self?.playIfNeeded()
            }
        }
        if watchdog == nil {
            watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                self?.playIfNeeded()
            }
        }
    }

    private func ensurePlayer() {
        if player != nil { return }
        let sampleRate = 44100
        let seconds = 1
        let dataSize = sampleRate * seconds * 2
        var d = Data()
        d.append(contentsOf: Array("RIFF".utf8))
        d.append(u32(36 + dataSize))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        d.append(u32(16))
        d.append(u16(1))              // PCM
        d.append(u16(1))              // mono
        d.append(u32(sampleRate))
        d.append(u32(sampleRate * 2)) // byteRate
        d.append(u16(2))              // blockAlign
        d.append(u16(16))             // bits
        d.append(contentsOf: Array("data".utf8))
        d.append(u32(dataSize))
        d.append(Data(count: dataSize))
        player = try? AVAudioPlayer(data: d)
        player?.numberOfLoops = -1
        player?.volume = 0
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    private func u16(_ v: Int) -> Data {
        var x = UInt16(truncatingIfNeeded: v).littleEndian
        return Data(bytes: &x, count: 2)
    }

    private func u32(_ v: Int) -> Data {
        var x = UInt32(truncatingIfNeeded: v).littleEndian
        return Data(bytes: &x, count: 4)
    }
}
