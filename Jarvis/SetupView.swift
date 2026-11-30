import SwiftUI

/// 首启配置：填服务器地址 + token（token 可以从电脑控制台复制）
struct SetupView: View {
    @EnvironmentObject var session: Session
    @State private var server = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("http://192.168.1.49:8000", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("访问令牌") {
                    SecureField("粘贴 token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("连接") {
                        Task { await connect() }
                    }
                    .disabled(server.isEmpty || token.isEmpty)
                    if let error {
                        Text(error).foregroundStyle(.red).font(.footnote)
                    }
                } footer: {
                    Text("token 在电脑控制台登录后可从浏览器 localStorage 里取，或让手表那边帮你生成一个。")
                }
            }
            .navigationTitle("连接 JARVIS")
        }
    }

    private func connect() async {
        error = nil
        session.server = server.trimmedTrailingSlash
        session.token = token
        do {
            let me: MePayload = try await session.api().get("/v1/me", as: MePayload.self)
            session.userName = me.displayName ?? ""
            session.spaceName = me.spaceName ?? ""
        } catch {
            self.error = error.localizedDescription
            session.token = ""
        }
    }
}
