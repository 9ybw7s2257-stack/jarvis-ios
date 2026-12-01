import Foundation
import UserNotifications
import ActivityKit

/// 通知（横幅/声音）+ 灵动岛实时活动
///
/// 注意：ActivityKit 的 `Activity` 类型是 iOS 16.1+。
/// 主 App 部署目标是 16.0，所以**不能在存储属性里直接写具体类型**（会编译失败），
/// 这里用 Any? 存，所有访问都在 #available(iOS 16.1, *) 分支里强转。
final class NotifyCenter: ObservableObject {

    @Published var authorized = false
    @Published var liveActive = false

    private var activityRef: Any?

    /// 由 RootView 注入：把手表 BLE 通道传进来
    var watchPush: ((String, String) -> Void)?

    func requestAuth() async {
        let ok = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await MainActor.run { self.authorized = ok }
    }

    /// 定一个 N 秒后的提醒（本地通知，不依赖服务器）
    func schedule(after seconds: TimeInterval, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let req = UNNotificationRequest(identifier: "jarvis-\(UUID().uuidString)",
                                        content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
        // 同时推给手表（手表会念出来 + 震一下）
        watchPush?(title, body)
    }

    // MARK: - 灵动岛（16.1+）

    func startLive() {
        guard #available(iOS 16.1, *) else {
            liveActive = false
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            liveActive = false
            return
        }
        let attrs = JarvisActivityAttributes(startedAt: Date())
        let state = JarvisActivityAttributes.ContentState(
            sentenceCount: 0, lastSentence: "", recording: true, battery: -1)
        if let a = try? Activity<JarvisActivityAttributes>.request(attributes: attrs, contentState: state) {
            activityRef = a
            liveActive = true
        } else {
            liveActive = false
        }
    }

    func updateLive(count: Int, last: String, recording: Bool, battery: Int) {
        guard #available(iOS 16.1, *),
              let a = activityRef as? Activity<JarvisActivityAttributes> else { return }
        let state = JarvisActivityAttributes.ContentState(
            sentenceCount: count, lastSentence: last, recording: recording, battery: battery)
        Task { await a.update(using: state) }
    }

    func stopLive() {
        guard #available(iOS 16.1, *),
              let a = activityRef as? Activity<JarvisActivityAttributes> else {
            liveActive = false
            return
        }
        Task {
            await a.end(dismissalPolicy: .immediate)
            await MainActor.run {
                self.activityRef = nil
                self.liveActive = false
            }
        }
    }
}
