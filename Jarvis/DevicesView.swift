import SwiftUI

/// 手表页：连接实时状态 + 手表快照 + **手机本地实时转写**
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
                Section("蓝牙") {
                    HStack {
                        Text("状态"); Spacer()
                        Text(linkText).foregroundStyle(linkColor)
                    }
                    LabeledContent("设备", value: ble.watchName.isEmpty ? "—" : ble.watchName)
                    LabeledContent("电量", value: ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—")
                    LabeledContent("录音", value: ble.watchRecording ? "正在录" : "已停止")
                    LabeledContent("手表待上传", value: String(ble.watchQueue))
                }

                Section("实时转写（手机本地）") {
                    LabeledContent("今天", value: "\(inbox.todayCount) 条")
                    LabeledContent("待同步", value: String(inbox.store.pending.count))
                    LabeledContent("已收文件", value: String(ble.received))
                    if inbox.todayCount == 0 {
                        Text("还没有转写。说几句话，等手表切段后会自动传过来。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("最近转写") {
                    let items = inbox.todayItems().prefix(30)
                    if items.isEmpty {
                        Text("—").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(items)) { it in
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.hhmmss(it.at))
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)
                                Text(it.text).font(.callout)
                                Spacer()
                                Image(systemName: it.uploaded ? "checkmark.icloud" : "clock")
                                    .font(.caption2)
                                    .foregroundStyle(it.uploaded ? .green : .orange)
                            }
                        }
                    }
                }

                Section {
                    Button("刷新状态") { ble.requestStatus() }
                    Button("立即同步到服务器") { inbox.retryPending() }
                } footer: {
                    Text("转写先在手机本地完成并保存，服务器只是备份与同步。没网时也能看到内容，联网后自动补传。")
                }
            }
            .navigationTitle("手表")
            .onAppear {
                ble.requestStatus()
                inbox.retryPending()
            }
            .onReceive(timer) { _ in
                if ble.state.contains("订阅") { ble.requestStatus() }
            }
        }
    }

    static func hhmmss(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }
}
