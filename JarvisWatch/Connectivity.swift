import Foundation
import WatchConnectivity

/// Watch ↔ iPhone 双向通道。
/// - requestTodos()：sendMessage 向手机请求今日待办（回包 key 约定为 "todos"）。
/// - sendAudio(url:)：用 transferFile 把录音文件发给手机（当前为占位实现）。
final class Connectivity: NSObject, ObservableObject {
    @Published var todos: [String] = []
    @Published var lastSync: Date?
    @Published var isReachable = false

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: - 发送

    /// 请求手机下发今日待办，回包 key 约定为 "todos"。
    func requestTodos() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload: [String: Any] = ["request": "todos"]

        if session.isReachable {
            session.sendMessage(payload) { [weak self] reply in
                self?.handleIncoming(reply)
            } errorHandler: { _ in
                // 手机不可达：降级为排队消息，等下次激活后送达。
                WCSession.default.transferUserInfo(payload)
            }
        } else {
            session.transferUserInfo(payload)
        }
    }

    /// 占位：把录音文件通过 transferFile 发给手机。
    func sendAudio(url: URL) {
        let session = WCSession.default
        guard session.activationState == .activated,
              FileManager.default.fileExists(atPath: url.path) else { return }
        session.transferFile(url, metadata: ["type": "audio"])
    }

    // MARK: - 接收

    private func handleIncoming(_ payload: [String: Any]) {
        guard let raw = payload["todos"] else { return }

        let list: [String]
        if let strings = raw as? [String] {
            list = strings
        } else if let dicts = raw as? [[String: Any]] {
            list = dicts.compactMap { $0["title"] as? String ?? $0["text"] as? String }
        } else {
            return
        }

        DispatchQueue.main.async {
            self.todos = list
            self.lastSync = Date()
        }
    }
}

// MARK: - WCSessionDelegate

extension Connectivity: WCSessionDelegate {
    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        DispatchQueue.main.async {
            self.isReachable = session.isReachable
        }
        if activationState == .activated {
            requestTodos()
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }
    #endif

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.isReachable = session.isReachable
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleIncoming(message)
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        handleIncoming(message)
        replyHandler(["ok": true])
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleIncoming(userInfo)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        handleIncoming(applicationContext)
    }
}
