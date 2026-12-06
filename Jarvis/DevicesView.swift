import Combine
import SwiftUI

/// 手表页（手表页的卡片语言）：渐变 hero + 表盘卡 + 白卡状态 + 今日转写
struct DevicesView: View {
    @ObservedObject var ble: BleAudioCentral
    @ObservedObject var inbox: AudioInbox

    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var connected: Bool {
        ble.state.contains("订阅") || ble.state.contains("已连接")
    }
    private var linkText: String {
        if ble.blePhase == "ready" { return ble.isFresh ? "已连接" : "状态超时" }
        if ble.state.contains("已断开") { return "已断开" }
        return ble.state
    }
    private var linkColor: Color {
        if ble.blePhase == "ready" { return ble.isFresh ? .green : .orange }
        return .red
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                hero
                WatchFaceCard(
                    name: ble.watchName,
                    battery: ble.watchBattery,
                    connected: connected,
                    recording: ble.watchRecording,
                    paused: ble.watchPaused,
                    queue: ble.watchQueue,
                    lastSeen: ble.isFresh ? "刚刚同步" : "状态超时",
                    onReconnect: { ble.forceReconnect() },
                    onDisconnect: { ble.forceDisconnect() }
                )
                statusCard
                if !inbox.lastUploadError.isEmpty {
                    Text("补传失败：" + inbox.lastUploadError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                diagCard
                if inbox.untranscribed > 0 || !inbox.retranscribeNote.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(inbox.retranscribeNote.isEmpty
                             ? "有 \(inbox.untranscribed) 段历史录音还没转写"
                             : inbox.retranscribeNote)
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        DSSecondaryButton(title: "补转历史录音", icon: "waveform.badge.magnifyingglass") {
                            inbox.retranscribeHistory()
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
                }
                if inbox.pending > 0 {
                    DSSecondaryButton(title: "清除失败项（本地文字保留）", icon: "xmark.circle") {
                        inbox.clearPending()
                    }
                }
                DSSecondaryButton(title: "重置链路（连不上点这个）", icon: "arrow.triangle.2.circlepath") {
                    ble.resetLink()
                }
                DSSecondaryButton(title: "让手表重建广播", icon: "antenna.radiowaves.left.and.right") {
                    ble.resetWatchLink()
                }
                todayCard
                if inbox.todayCount > 0 {
                    transcriptCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .background(DS.canvas)
        .onReceive(timer) { _ in }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("我的手表")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            HStack(spacing: 8) {
                Circle().fill(connected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(linkText)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
            }
            Text(ble.watchName.isEmpty ? "尚未配对" : ble.watchName)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.heroGradient)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var diagCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("蓝牙诊断").font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.sub)
                Spacer()
                Text(ble.blePhase).font(.system(size: 11)).foregroundStyle(DS.blue)
            }
            ForEach(Array(ble.eventLog.suffix(8).reversed()), id: \.self) { line in
                Text(line)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DS.sub)
            }
            if ble.eventLog.isEmpty {
                Text("暂无事件").font(.system(size: 10)).foregroundStyle(DS.sub)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
    }

    private func hhmm(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d) + " 的录音"
    }

    private var statusCard: some View {
        VStack(spacing: 12) {
            statRow("电量", ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—")
            Divider()
            statRow("录音", ble.watchRecording ? "正在录" : (ble.watchPaused ? "已暂停" : "已停止"))
            Divider()
            statRow("手表队列", "\(ble.watchQueue) 段")
            Divider()
            statRow("手机补传", inbox.uploadNote.isEmpty
                    ? (inbox.pending > 0 ? "待传 \(inbox.pending) 段（自动重试中）" : "已同步")
                    : inbox.uploadNote)
            Divider()
            statRow("最近同步", ble.isFresh ? "刚刚" : "超时")
            Divider()
            statRow("已同步到", inbox.lastSyncedAt.map { hhmm($0) } ?? "—")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
    }

    private var todayCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("今天已收").font(.system(size: 12)).foregroundStyle(DS.sub)
                Text("\(inbox.todayCount) 句").font(.system(size: 22, weight: .bold)).foregroundStyle(DS.ink)
            }
            Spacer()
            HStack(spacing: 8) {
                DSPrimaryButton(title: "立即切片", icon: "scissors") {
                    ble.requestFlushNow()
                }
                .frame(width: 120)
                DSSecondaryButton(title: "补拉历史", icon: "arrow.down.circle") {
                    Task { await inbox.backfill(days: 7) }
                }
                .frame(width: 120)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("今天收到的转写")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DS.sub)
            ForEach(Array(inbox.todayItems().suffix(8).reversed())) { item in
                HStack(alignment: .top, spacing: 8) {
                    Text(Self.hhmm(item.at))
                        .font(.system(size: 11))
                        .foregroundStyle(DS.sub)
                        .frame(width: 44, alignment: .leading)
                    Text(item.text)
                        .font(.system(size: 13))
                        .foregroundStyle(DS.ink)
                        .lineLimit(2)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
    }

    private func statRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 13)).foregroundStyle(DS.sub)
            Spacer()
            Text(v).font(.system(size: 14, weight: .semibold)).foregroundStyle(DS.ink)
        }
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}
