import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var session: Session
    @State private var me: MePayload?

    var body: some View {
        NavigationStack {
            Form {
                Section("账号") {
                    LabeledContent("名字", value: me?.displayName ?? session.userName)
                    LabeledContent("空间", value: me?.spaceName ?? session.spaceName)
                }
                Section("服务器") {
                    LabeledContent("地址", value: session.server)
                }
                Section {
                    Button("退出登录", role: .destructive) { session.signOut() }
                }
                Section {
                    NavigationLink("修改连接") { SetupView() }
                } footer: {
                    Text("免费开发者账号构建的 App 每 7 天需要重新签名一次（Xcode 或 AltStore 重装）。")
                }
            }
            .navigationTitle("我的")
            .task {
                me = try? await session.api().get("/v1/me", as: MePayload.self)
            }
        }
    }
}
