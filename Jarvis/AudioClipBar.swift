import AVFoundation
import SwiftUI

/// 原始录音播放条：贴在某句话下面，证明"这句话确实被录到过"
struct AudioClipBar: View {
    let url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var progress: Double = 0
    @State private var timer: Timer?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                toggle()
            } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(DS.blue)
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
                .frame(width: 40, alignment: .trailing)
        }
        .onDisappear { stop() }
    }

    private var durationText: String {
        let total = player?.duration ?? 0
        let cur = (player?.currentTime ?? 0)
        return String(format: "%.0f/%.0fs", cur, total)
    }

    private func toggle() {
        if playing {
            stop()
            return
        }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        player?.play()
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            guard let p = player, p.duration > 0 else { return }
            progress = p.currentTime / p.duration
            if !p.isPlaying { stop() }
        }
    }

    private func stop() {
        player?.stop()
        playing = false
        progress = 0
        timer?.invalidate()
        timer = nil
    }
}
