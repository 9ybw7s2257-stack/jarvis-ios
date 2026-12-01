import WidgetKit
import SwiftUI
import ActivityKit

@main
@available(iOS 16.1, *)
struct JarvisWidgetsBundle: WidgetBundle {
    var body: some Widget {
        JarvisLiveActivity()
    }
}

@available(iOS 16.1, *)
struct JarvisLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JarvisActivityAttributes.self) { context in
            HStack(spacing: 10) {
                Image(systemName: context.state.recording ? "waveform.circle.fill" : "pause.circle")
                    .font(.title2)
                    .foregroundStyle(context.state.recording ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("JARVIS 记录中").font(.caption).bold()
                    Text(context.state.lastSentence.isEmpty ? "等待说话…" : context.state.lastSentence)
                        .font(.caption2)
                        .lineLimit(2)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("\(context.state.sentenceCount)").font(.headline)
                    Text("句").font(.caption2)
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.75))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.recording ? "waveform" : "pause")
                        .foregroundStyle(context.state.recording ? .green : .orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.battery)%").font(.caption2)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.lastSentence.isEmpty ? "等待说话…" : context.state.lastSentence)
                        .font(.caption2).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("今天已记 \(context.state.sentenceCount) 句")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: context.state.recording ? "waveform" : "pause")
                    .foregroundStyle(context.state.recording ? .green : .orange)
            } compactTrailing: {
                Text("\(context.state.sentenceCount)").font(.caption2)
            } minimal: {
                Image(systemName: "waveform")
            }
        }
    }
}
