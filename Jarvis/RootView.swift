import SwiftUI

struct RootView: View {
    @EnvironmentObject var session: Session
    @StateObject private var ble = BleAudioCentral()
    @StateObject private var inbox = AudioInbox()
    @State private var speechOK = false

    var body: some View {
        TabView {
            TodayView().tabItem { Label("今天", systemImage: "sun.max") }
            ChatView().tabItem { Label("对话", systemImage: "mic") }
            ReviewView().tabItem { Label("回顾", systemImage: "text.book.closed") }
            DevicesView(ble: ble, inbox: inbox)
                .tabItem { Label("手表", systemImage: "applewatch") }
            DataSourcesView().tabItem { Label("数据", systemImage: "heart.text.square") }
            SettingsView().tabItem { Label("我的", systemImage: "person") }
        }
        .task {
            speechOK = await PhoneASR.requestAuth()
            inbox.configure(api: session.api())
            ble.onFile = { name, data, wake, ts in
                inbox.ingest(name: name, data: data, wake: wake, ts: ts)
            }
            ble.start()
        }
        .onChange(of: session.token) { _ in
            inbox.configure(api: session.api())
        }
    }
}
