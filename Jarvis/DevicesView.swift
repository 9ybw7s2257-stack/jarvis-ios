import SwiftUI

/// 手表页：BLE 连接状态 + 手机端 ASR 队列（验证链路用）
struct DevicesView: View {
    @ObservedObject var ble: BleAudioCentral
    @ObservedObject var inbox: AudioInbox

    var body: some View {
        NavigationStack {
            Form {
                Section("蓝牙") {
                    LabeledContent("状态", value: ble.state)
                    LabeledContent("已收文件", value: String(ble.received))
                }
                Section("手机端识别") {
                    LabeledContent("待转写", value: String(inbox.pending))
                    if !inbox.lastText.isEmpty {
                        Text(inbox.lastText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("手表录音通过蓝牙传到手机，在手机上做端侧识别，再把文字回传服务器。音频不会离开手机。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("手表")
        }
    }
}
