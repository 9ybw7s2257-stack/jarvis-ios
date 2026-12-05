import WidgetKit
import SwiftUI
import ActivityKit

@main
struct JarvisWidgetsBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 17.0, *) {
            JarvisTodayWidget()
        }
        JarvisLiveActivity()
    }
}

/// 灵动岛/实时活动要求 iOS 16.1+，工程部署目标是 16.0，
/// 所以整个 Widget 必须标 @available，否则 result builder 会报
/// "does not implement buildBlock ... with sufficient availability"。
@available(iOS 16.1, *)
struct JarvisLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JarvisActivityAttributes.self) { context in
            HStack(spacing: 10) {
                Image(systemName: context.state.recording ? "waveform.circle.fill" : "pause.circle")
                    .font(.title2)
                    .foregroundStyle(context.state.recording ? Color.green : Color.orange)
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
            .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.recording ? "waveform" : "pause")
                        .foregroundStyle(context.state.recording ? Color.green : Color.orange)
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
                        .font(.caption2).foregroundStyle(Color.secondary)
                }
            } compactLeading: {
                Image(systemName: context.state.recording ? "waveform" : "pause")
                    .foregroundStyle(context.state.recording ? Color.green : Color.orange)
            } compactTrailing: {
                Text("\(context.state.sentenceCount)").font(.caption2)
            } minimal: {
                Image(systemName: "waveform")
            }
        }
    }
}
