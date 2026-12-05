import AVFoundation
import SwiftUI
import Combine

/// 全局只允许一条录音在播：点新的会自动停掉上一条
final class AudioPlaybackCenter: ObservableObject {
    static let shared = AudioPlaybackCenter()
    @Published var currentID: UUID?
    private var player: AVPlayer?
    func play(id: UUID, player p: AVPlayer) {
        if let old = player, currentID != id { old.pause() }
        player = p
        currentID = id
    }
    func stop(id: UUID) {
        if currentID == id {
            player?.pause()
            currentID = nil
        }
    }
}

/// 原始录音播放条：支持本地文件 + 服务器地址（AVAudioPlayer 不能播 http，必须用 AVPlayer）
struct AudioClipBar: View {
    let url: URL

    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var progress: Double = 0
    @State private var duration: Double = 0
    @State private var current: Double = 0
    @State private var timeObserver: Any?
    @State private var loadError = false
    @State private var myID = UUID()
    @ObservedObject private var center = AudioPlaybackCenter.shared

    var body: some View {
        HStack(spacing: 10) {
            Button { toggle() } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(loadError ? Color.secondary : DS.blue)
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

            Text(durationText)
                .font(.system(size: 10))
                .foregroundStyle(DS.sub)
                .frame(width: 52, alignment: .trailing)
        }
        .onAppear { prepare() }
        .onDisappear { stop() }
        .onChange(of: center.currentID) { cur in
            if cur != myID && playing { pauseOnly() }
        }
    }

    private var durationText: String {
        if loadError { return "无法播放" }
        if duration <= 0 { return "加载中…" }
        return String(format: "%.0f/%.0fs", current, duration)
    }

    private func prepare() {
        guard player == nil else { return }
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        player = p
        // 时长（本地/远程都走 asset.load）
        Task {
            let asset = AVURLAsset(url: url)
            if let d = try? await asset.load(.duration) {
                let secs = CMTimeGetSeconds(d)
                if secs.isFinite, secs > 0 { await MainActor.run { duration = secs } }
            } else {
                await MainActor.run { loadError = true }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
                                                 queue: .main) { t in
            current = CMTimeGetSeconds(t)
            if duration > 0 { progress = min(1, current / duration) }
            if let item = p.currentItem, item.status == .failed { loadError = true; playing = false }
        }
    }

    private func toggle() {
        guard let p = player else { return }
        if playing {
            p.pause()
            playing = false
        } else {
            if duration > 0, current >= duration - 0.2 { p.seek(to: .zero); current = 0; progress = 0 }
            AudioPlaybackCenter.shared.play(id: myID, player: p)
            p.play()
            playing = true
        }
    }

    private func pauseOnly() {
        player?.pause()
        playing = false
    }

    private func stop() {
        AudioPlaybackCenter.shared.stop(id: myID)
        player?.pause()
        playing = false
        if let o = timeObserver, let p = player { p.removeTimeObserver(o) }
        timeObserver = nil
    }
}
