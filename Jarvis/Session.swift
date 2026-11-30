import Foundation
import SwiftUI

/// 全局会话：服务器地址 + token（存 UserDefaults，等价 Android 侧的 prefs）
@MainActor
final class Session: ObservableObject {
    @Published var server: String {
        didSet { UserDefaults.standard.set(server, forKey: "jarvis.server") }
    }
    @Published var token: String {
        didSet { UserDefaults.standard.set(token, forKey: "jarvis.token") }
    }
    @Published var userName: String = ""
    @Published var spaceName: String = ""

    var isConfigured: Bool { !server.isEmpty && !token.isEmpty }

    init() {
        server = UserDefaults.standard.string(forKey: "jarvis.server") ?? ""
        token = UserDefaults.standard.string(forKey: "jarvis.token") ?? ""
    }

    func api() -> APIClient { APIClient(server: server, token: token) }

    func signOut() {
        token = ""
        UserDefaults.standard.removeObject(forKey: "jarvis.token")
    }
}
