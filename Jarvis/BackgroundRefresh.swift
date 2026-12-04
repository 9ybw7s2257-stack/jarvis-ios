import BackgroundTasks
import SwiftUI

/// 后台刷新（BGAppRefreshTask）
///
/// 说明（对齐豆包那份）：设置里的「后台 App 刷新」是 iOS 系统行，不是我们画的开关。
/// 只要 App 声明了 BGTaskSchedulerPermittedIdentifiers 且被打开过一次，系统就会展示；
/// 我们的代码只负责注册 handler + 提交请求。
///
/// 限制：用户上滑划掉 App 后，常规 BGAppRefreshTask 不再稳定触发；
/// 低电量模式也会抑制。这里只做「补传 + 补拉」，不指望它保活。
enum BackgroundRefresh {
    static let taskID = "com.houmingzhan.jarvis.refresh"
    /// 最近一次提交失败原因（设置页展示，定位"为什么没有后台刷新开关"）
    static var lastError: String = ""

    /// 在 App 启动时调用（JarvisApp.init）
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
        // 启动时立刻排一次：iOS 只有在看到真实的 BGTask 请求后，
        // 才更稳定地把「后台 App 刷新」这一行显示在设置里
        schedule()
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // 先排下一次，避免 handler 里抛错导致断链
        schedule()

        let work = Task {
            var ok = true
            await MainActor.run {
                SharedRuntime.inbox?.retryPending()
            }
            // 给后台一点时间跑完补拉（最多 12 秒）
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if let inbox = await MainActor.run(body: { SharedRuntime.inbox }) {
                await inbox.backfill(days: 2)
            }
            task.setTaskCompleted(success: ok)
            _ = ok
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    /// 提交下一次刷新（最早 30 分钟后，系统择机）
    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: taskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(req)
        } catch {
            lastError = String(describing: error)
            print("[bg] submit failed: \(error)")
        }
    }

    /// 系统设置里「后台 App 刷新」的当前状态
    static var statusText: String {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: return "已开启"
        case .denied: return "已关闭（去设置里打开）"
        case .restricted: return "被系统限制"
        @unknown default: return "未知"
        }
    }

    static var isAvailable: Bool {
        UIApplication.shared.backgroundRefreshStatus == .available
    }

    /// 跳到本 App 的系统设置页（用户手动开后台刷新/通知）
    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// 让后台任务能拿到同一个 AudioInbox 实例（由 RootView 注入）
enum SharedRuntime {
    static weak var inbox: AudioInbox?
}
