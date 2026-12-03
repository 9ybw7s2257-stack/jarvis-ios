import Combine
import SwiftUI

/// 手表页：连接状态 + 按小时分组的实时转写（句子级）
struct DevicesView: View {
    @ObservedObject var ble: BleAudioCentral
    @ObservedObject var inbox: AudioInbox

    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var linkText: String {
        if ble.state.contains("订阅") { return ble.isFresh ? "已连接" : "已连接（状态超时）" }
        if ble.state.contains("已断开") { return "已断开" }
        return ble.state
    }
    private var linkColor: Color {
        if ble.state.contains("订阅") { return ble.isFresh ? .green : .orange }
        return .red
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    WatchFaceCard(
                        name: ble.watchName,
                        battery: ble.watchBattery,
                        connected: ble.state.contains("订阅") || ble.state.contains("已连接"),
                        recording: ble.watchRecording,
                        queue: ble.watchQueue,
                        lastSeen: ble.isFresh ? "刚刚同步" : "状态超时",
                        onReconnect: { ble.forceReconnect() },
                        onDisconnect: { ble.forceDisconnect() }
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                } header: {
                    Text("设备")
                } footer: {
                    Text(linkText).foregroundStyle(linkColor)
                }
                Section("手表状态") {
                    HStack { Text("状态"); Spacer(); Text(linkText).foregroundStyle(linkColor) }
                    LabeledContent("设备", value: ble.watchName.isEmpty ? "—" : ble.watchName)
                    LabeledContent("电量", value: ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—")
                    LabeledContent("录音", value: ble.watchRecording ? "正在录" : "已停止")
                    LabeledContent("手表待上传", value: String(ble.watchQueue))
                }

                Section("今天") {
                    LabeledContent("句子", value: "\(inbox.todayCount) 句")
                    LabeledContent("待同步", value: String(inbox.store.pending.count))
                    LabeledContent("连接文件", value: String(ble.received))
                }

                let groups = inbox.hourlyToday()
                if groups.isEmpty {
                    Section("转写") {
                        Text("还没有内容。说几句话，等手表切段后会自动传过来。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(groups, id: \.hour) { g in
                        Section("\(g.hour):00 - \(g.hour + 1):00（\(g.items.count) 句）") {
                            ForEach(g.items) { it in
                                row(it)
                            }
                        }
                    }
                }

                Section {
                    Button("刷新状态") { ble.requestStatus() }
                    Button("立即同步") { inbox.retryPending() }
                } footer: {
                    Text("转写在手机本地完成；句子按标点切分，不是按秒。服务器只做备份与总结。")
                }
            }
            .navigationTitle("手表")
            .onAppear { ble.requestStatus(); inbox.retryPending(); inbox.refreshCounts() }
            .onReceive(timer) { _ in if ble.state.contains("订阅") { ble.requestStatus() } }
        }
    }

    @ViewBuilder
    private func row(_ it: TranscriptStore.Item) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(Self.hhmm(it.at)).font(.caption2).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(it.text).font(.callout)
            Spacer()
            Button {
                inbox.store.toggleStar(it.id)
                inbox.refreshCounts()
            } label: {
                Image(systemName: it.starred ? "star.fill" : "star")
                    .foregroundStyle(it.starred ? .yellow : .gray)
            }
            .buttonStyle(.borderless)
            Image(systemName: it.uploaded ? "checkmark.icloud" : "clock")
                .font(.caption2).foregroundStyle(it.uploaded ? .green : .orange)
        }
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
