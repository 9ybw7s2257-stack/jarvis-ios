import SwiftUI
import Combine

/// 应用外壳：抄饭耳「无底部 Tab 栏、卡片流为主」的形态
/// 顶部无导航栏，底部一条悬浮胶囊（今天 / 回顾 / 手表 / 我的）
struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var session: Session
    @StateObject private var ble = BleAudioCentral.shared
    @StateObject private var inbox = AudioInbox()
    @StateObject private var notify = NotifyCenter()
    @State private var speechOK = false
    @State private var tab: Int = 0

    private let tabs: [(title: String, icon: String)] = [
        ("今天", "sun.max.fill"),
        ("等你看", "checklist"),
        ("回顾", "text.book.closed.fill"),
        ("手表", "applewatch"),
        ("我的", "person.crop.circle.fill")
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            DS.canvas.ignoresSafeArea()

            Group {
                switch tab {
                case 0: TodayView(inbox: inbox, ble: ble)
                case 1: PendingTodosView()
                case 2: ReviewView()
                case 3: DevicesView(ble: ble, inbox: inbox)
                default: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 76)   // 给悬浮栏让位

            floatingBar
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                ble.forceReconnect()
                // 10 秒后仍无数据 → 只重建一次（避免无限重建导致完全连不上）
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    if !ble.isFresh { ble.recreateCentralOnce() }
                }
            }
        }
        .environmentObject(inbox)
        .task {
            speechOK = await PhoneASR.requestAuth()
            SharedRuntime.inbox = inbox
            inbox.configure(api: session.api())
            await inbox.backfill(days: 7)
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

    // MARK: - 悬浮底部栏（白胶囊 + 蓝色选中）

    private var floatingBar: some View {
        HStack(spacing: 4) {
            ForEach(0..<tabs.count, id: \.self) { i in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { tab = i }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tabs[i].icon)
                            .font(.system(size: 15, weight: .semibold))
                        if tab == i {
                            Text(tabs[i].title)
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(tab == i ? Color.white : DS.sub)
                    .padding(.horizontal, tab == i ? 14 : 12)
                    .padding(.vertical, 10)
                    .background(tab == i ? DS.blue : Color.clear)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Color.white)
        .clipShape(Capsule())
        .shadow(color: Color.black.opacity(0.12), radius: 18, x: 0, y: 6)
        .padding(.bottom, 10)
    }
}
