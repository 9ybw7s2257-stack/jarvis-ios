import SwiftUI

@main
struct JarvisApp: App {
    @StateObject private var session = Session()
    @StateObject private var router = URLRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if session.isConfigured {
                    RootView().environmentObject(session)
                } else {
                    SetupView().environmentObject(session)
                }
            }
            .environmentObject(router)
            .onChange(of: scenePhase) { phase in
                if phase == .background { BackgroundRefresh.schedule() }
            }
            .onOpenURL { url in
                router.handle(url)
            }
        }
    }
}

/// 接收 jarvis:// 链接：
///   jarvis://notify?title=短信&body=内容   → 转给手表播报
///   jarvis://remind?after=600&title=...    → 定一个 N 秒后的提醒
final class URLRouter: ObservableObject {
    static let shared = URLRouter()

    /// 由 RootView 注入
    var onNotify: ((String, String) -> Void)?
    var onRemind: ((TimeInterval, String, String) -> Void)?

    func handle(_ url: URL) {
        guard url.scheme == "jarvis" else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let q = comps?.queryItems ?? []
        func val(_ k: String) -> String {
            q.first(where: { $0.name == k })?.value ?? ""
        }
        switch url.host {
        case "notify":
            onNotify?(val("title"), val("body"))
        case "remind":
            let after = TimeInterval(val("after")) ?? 600
            onRemind?(after, val("title"), val("body"))
        default:
            break
        }
    }
}
