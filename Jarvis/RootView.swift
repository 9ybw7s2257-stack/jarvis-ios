import SwiftUI
import Combine

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var session: Session
    @StateObject private var ble = BleAudioCentral()
    @StateObject private var inbox = AudioInbox()
    @StateObject private var notify = NotifyCenter()
    @State private var speechOK = false

    var body: some View {
        TabView {
            TodayView(inbox: inbox, ble: ble)
                .tabItem { Label("今天", systemImage: "sun.max") }
            ReviewView()
                .tabItem { Label("回顾", systemImage: "text.book.closed") }
            DevicesView(ble: ble, inbox: inbox)
                .tabItem { Label("手表", systemImage: "applewatch") }
            DataSourcesView()
                .tabItem { Label("数据", systemImage: "heart.text.square") }
            SettingsView()
                .tabItem { Label("我的", systemImage: "person") }
        }
        .onChange(of: scenePhase) { phase in
            // 回到前台：最常见的失联场景（后台挂起后订阅失效）
            if phase == .active {
                ble.forceReconnect()
            }
        }
        .environmentObject(inbox)
        .task {
            speechOK = await PhoneASR.requestAuth()
            inbox.configure(api: session.api())
            await inbox.backfill(days: 7)   // 换手机/断连/重装都能恢复历史
            ble.api = session.api()
            notify.watchPush = { title, body in
                ble.pushNotificationToWatch(title: title, body: body)
            }
            URLRouter.shared.onNotify = { title, body in
                ble.pushNotificationToWatch(title: title, body: body)
            }
            URLRouter.shared.onRemind = { after, title, body in
                notify.schedule(after: after, title: title, body: body)
            }
            ble.start()
        }
        .onChange(of: session.token) { _ in
            inbox.configure(api: session.api())
            ble.api = session.api()
        }
    }
}
