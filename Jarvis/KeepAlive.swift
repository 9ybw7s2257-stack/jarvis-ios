import Foundation
import AVFoundation

/// iOS 没有"常驻"开关。侧载环境下唯一能稳定保住进程的手段：
/// 播放一段循环的静音音频，让 audio 后台模式把 App 一直挂活着。
/// 代价是持续耗电（约每小时 1~3%），所以做成设置项，默认开、可关。
final class KeepAlive {
    static let shared = KeepAlive()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var observer: NSObjectProtocol?

    var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "keepalive_audio") == nil { return true }
            return UserDefaults.standard.bool(forKey: "keepalive_audio")
        }
        set { UserDefaults.standard.set(newValue, forKey: "keepalive_audio") }
    }

    func start() {
        guard enabled, engine == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let e = AVAudioEngine()
            let p = AVAudioPlayerNode()
            e.attach(p)
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1) else { return }
            e.connect(p, to: e.mainMixerNode, format: fmt)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 8000) else { return }
            buf.frameLength = 8000          // 全零 = 静音
            p.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
            try e.start()
            p.play()

            engine = e
            player = p
            NSLog("[jarvis] keepalive audio started")

            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .ended { self.engine?.stop(); self.engine = nil; self.start() }
            }
        } catch {
            NSLog("[jarvis] keepalive fail \(error)")
        }
    }

    func stop() {
        engine?.stop()
        engine = nil
        player = nil
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
    }
}
