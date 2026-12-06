import SwiftUI

/// 手表表盘卡：表身 + 电量环 + 连接状态 + 队列 + 两个按钮
/// 用户明确要求「手机 UI 要能看出手表长什么样」，不要白纸+文字。
struct WatchFaceCard: View {
    let name: String
    let battery: Int
    let connected: Bool
    let recording: Bool
    let paused: Bool
    let queue: Int
    let lastSeen: String
    let onReconnect: () -> Void
    let onDisconnect: () -> Void

    private var ringColor: Color {
        if battery < 0 { return .gray }
        if battery < 20 { return .red }
        if battery < 40 { return .orange }
        return .cyan
    }

    var body: some View {
        VStack(spacing: 14) {
            watchBody
            statusRow
            buttons
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    // MARK: - 表身

    private var watchBody: some View {
        ZStack {
            // 表带
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 62, height: 210)
            // 表壳
            RoundedRectangle(cornerRadius: 34)
                .fill(Color(.systemBackground))
                .frame(width: 150, height: 178)
                .overlay(
                    RoundedRectangle(cornerRadius: 34)
                        .stroke(Color(.separator), lineWidth: 2)
                )
            // 屏幕内容
            VStack(spacing: 6) {
                batteryRing
                Text(name.isEmpty ? "JARVIS 表" : name)
                    .font(.footnote).bold()
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle().fill(recording ? Color.red : (paused ? Color.orange : Color.gray))
                        .frame(width: 6, height: 6)
                    Text(recording ? "录音中" : (paused ? "已暂停" : "已停止"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            // 表冠
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 8, height: 26)
                .offset(x: 80)
        }
        .frame(height: 220)
    }

    private var batteryRing: some View {
        ZStack {
            Circle()
                .stroke(Color(.quaternarySystemFill), lineWidth: 7)
            Circle()
                .trim(from: 0, to: battery >= 0 ? CGFloat(battery) / 100.0 : 0)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(battery >= 0 ? "\(battery)%" : "—")
                .font(.subheadline).bold()
                .foregroundStyle(ringColor)
        }
        .frame(width: 78, height: 78)
    }

    // MARK: - 状态

    private var statusRow: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(connected ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(connected ? "已连接" : "未连接")
                    .font(.callout).bold()
                if lastSeen.isEmpty == false {
                    Text("· " + lastSeen)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if queue > 0 {
                Text("正在补传 \(queue) 段")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: onReconnect) {
                Label("重新连接", systemImage: "arrow.clockwise")
                    .font(.callout).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button(action: onDisconnect) {
                Label("断开", systemImage: "xmark")
                    .font(.callout).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }
}
