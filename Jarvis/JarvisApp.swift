import SwiftUI

@main
struct JarvisApp: App {
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            if session.isConfigured {
                RootView().environmentObject(session)
            } else {
                SetupView().environmentObject(session)
            }
        }
    }
}
