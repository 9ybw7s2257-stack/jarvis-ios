import Foundation
import SwiftUI

/// 全局会话：服务器地址 + token（存 UserDefaults，等价 Android 侧的 prefs）
@MainActor
final class Session: ObservableObject {
    /// App Group：小组件要读同一份账号信息（正式签名版走共享容器，侧载版回退到手填）
    static let shared = UserDefaults(suiteName: "group.com.houmingzhan.jarvis")

    @Published var server: String {
        didSet {
            UserDefaults.standard.set(server, forKey: "jarvis.server")
            Session.shared?.set(server, forKey: "jarvis.server")
        }
    }
    /// 备用地址（内网穿透）。家里局域网不可达时自动用这个
    @Published var backupServer: String {
        didSet { UserDefaults.standard.set(backupServer, forKey: "jarvis.server.backup") }
    }
    @Published var token: String {
        didSet {
            UserDefaults.standard.set(token, forKey: "jarvis.token")
            Session.shared?.set(token, forKey: "jarvis.token")
        }
    }
    @Published var userName: String = ""
    @Published var spaceName: String = ""

    var isConfigured: Bool { !server.isEmpty && !token.isEmpty }

    init() {
        server = UserDefaults.standard.string(forKey: "jarvis.server") ?? ""
        backupServer = UserDefaults.standard.string(forKey: "jarvis.server.backup")
            ?? "http://k9cbae82.natappfree.cc"
        token = UserDefaults.standard.string(forKey: "jarvis.token") ?? ""
        Session.shared?.set(server, forKey: "jarvis.server")
        Session.shared?.set(backupServer, forKey: "jarvis.server.backup")
        Session.shared?.set(token, forKey: "jarvis.token")
    }

    func api() -> APIClient { APIClient(server: server, token: token, backup: backupServer) }

    func signOut() {
        token = ""
        UserDefaults.standard.removeObject(forKey: "jarvis.token")
    }
}
