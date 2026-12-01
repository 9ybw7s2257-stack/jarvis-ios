import SwiftUI

/// 手表页：连接状态 / 设备名 / 电量 / 录音状态 / 队列
struct DevicesView: View {
    @ObservedObject var ble: BleAudioCentral
    @ObservedObject var inbox: AudioInbox

    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Form {
                Section("蓝牙") {
                    LabeledContent("状态", value: ble.state)
                    LabeledContent("设备", value: ble.watchName.isEmpty ? "—" : ble.watchName)
                    LabeledContent("电量", value: ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—")
                    LabeledContent("录音", value: ble.watchRecording ? "正在录" : "已停止")
                    LabeledContent("待上传", value: String(ble.watchQueue))
                    LabeledContent("已收文件", value: String(ble.received))
                }
                Section("手机端识别") {
                    LabeledContent("待转写", value: String(inbox.pending))
                    if !inbox.lastText.isEmpty {
                        Text(inbox.lastText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("刷新状态") { ble.requestStatus() }
                } footer: {
                    Text("手表录音通过蓝牙传到手机，在手机上做端侧识别，再把文字回传服务器。音频不会离开手机。")
                }
            }
            .navigationTitle("手表")
            .onAppear { ble.requestStatus() }
            .onReceive(timer) { _ in
                if ble.state.contains("订阅") { ble.requestStatus() }
            }
        }
    }
}
