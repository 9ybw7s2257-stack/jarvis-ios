import Foundation
import UserNotifications
import ActivityKit

/// 通知（横幅/声音）+ 灵动岛实时活动
final class NotifyCenter: ObservableObject {

    @Published var authorized = false
    @Published var liveActive = false

    private var activity: Activity<JarvisActivityAttributes>?

    func requestAuth() async {
        let ok = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await MainActor.run { self.authorized = ok }
    }

    /// 定一个 N 分钟后的提醒（本地通知，不依赖服务器）
    func schedule(after seconds: TimeInterval, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let req = UNNotificationRequest(identifier: "jarvis-\(UUID().uuidString)",
                                        content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - 灵动岛

    func startLive() {
        guard #available(iOS 16.1, *), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attrs = JarvisActivityAttributes(startedAt: Date())
        let state = JarvisActivityAttributes.ContentState(
            sentenceCount: 0, lastSentence: "", recording: true, battery: -1)
        activity = try? Activity.request(attributes: attrs, contentState: state)
        liveActive = activity != nil
    }

    func updateLive(count: Int, last: String, recording: Bool, battery: Int) {
        guard #available(iOS 16.1, *), let a = activity else { return }
        let state = JarvisActivityAttributes.ContentState(
            sentenceCount: count, lastSentence: last, recording: recording, battery: battery)
        Task { try? await a.update(using: state) }
    }

    func stopLive() {
        guard #available(iOS 16.1, *), let a = activity else { return }
        Task {
            await a.end(dismissalPolicy: .immediate)
            await MainActor.run { self.liveActive = false }
        }
    }
}
