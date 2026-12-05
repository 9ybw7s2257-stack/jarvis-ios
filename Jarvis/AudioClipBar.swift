import AVFoundation
import SwiftUI
import Combine

/// 全局播放中心：只有一个 AVPlayer 实例。
/// 之前每条录音各建一个 AVPlayer，连点几条后系统资源耗尽就再也播不出来。
final class AudioPlaybackCenter: ObservableObject {
    static let shared = AudioPlaybackCenter()

    @Published var playingID: UUID?
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var failed = false

    private var player: AVPlayer?
    private var observer: Any?
    private var loadedID: UUID?
    private var watchdog: DispatchWorkItem?

    func toggle(id: UUID, url: URL) {
        if playingID == id, let p = player {
            p.pause()
            playingID = nil
            return
        }
        load(id: id, url: url)
    }

    private func load(id: UUID, url: URL) {
        teardown()
        failed = false
        current = 0
        duration = 0
        loadedID = id

        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        player = p
        playingID = id

        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
                                             queue: .main) { [weak self] t in
            guard let self else { return }
            self.current = CMTimeGetSeconds(t)
            if self.duration > 0 { self.current = min(self.current, self.duration) }
            if let it = p.currentItem, it.status == .failed {
                self.failed = true
                self.playingID = nil
            }
        }

        Task {
            let asset = AVURLAsset(url: url)
            if let d = try? await asset.load(.duration) {
                let s = CMTimeGetSeconds(d)
                await MainActor.run {
                    if self.loadedID == id, s.isFinite, s > 0 { self.duration = s }
                }
            } else {
                await MainActor.run { if self.loadedID == id { self.failed = true } }
            }
        }

        // 远程地址首帧可能慢，10 秒还没出声就标失败，免得 UI 卡在"加载中"
        watchdog?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            guard let self, self.playingID == id, self.current == 0 else { return }
            self.failed = true
        }
        watchdog = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: wd)

        p.play()
    }

    func stop(id: UUID) {
        if playingID == id {
            player?.pause()
            playingID = nil
        }
    }

    private func teardown() {
        if let o = observer, let p = player { p.removeTimeObserver(o) }
        observer = nil
        watchdog?.cancel()
        player?.pause()
        player = nil
    }
}

/// 原始录音播放条
struct AudioClipBar: View {
    let url: URL
    @State private var myID = UUID()
    @ObservedObject private var center = AudioPlaybackCenter.shared

    private var mine: Bool { center.playingID == myID }
    private var progress: Double {
        guard mine, center.duration > 0 else { return 0 }
        return min(1, center.current / center.duration)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { center.toggle(id: myID, url: url) } label: {
                Image(systemName: mine ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(center.failed && mine ? Color.secondary : DS.blue)
            }
            .buttonStyle(.plain)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(DS.line)
                    Capsule().fill(DS.blue.opacity(0.8))
                        .frame(width: max(2, geo.size.width * progress))
                }
            }
            .frame(height: 4)

            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(DS.sub)
                .frame(width: 56, alignment: .trailing)
        }
        .onDisappear { center.stop(id: myID) }
    }

    private var text: String {
        if mine && center.failed { return "无法播放" }
        if mine {
            if center.duration <= 0 { return "加载中…" }
            return String(format: "%.0f/%.0fs", center.current, center.duration)
        }
        return center.duration > 0 && center.playingID != nil ? "" : ""
    }
}
