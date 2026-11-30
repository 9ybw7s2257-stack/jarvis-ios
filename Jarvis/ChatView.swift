import SwiftUI

struct ChatMessage: Identifiable {
    let id = UUID()
    let mine: Bool
    let text: String
}

struct ChatView: View {
    @EnvironmentObject var session: Session
    @State private var messages: [ChatMessage] = []
    @State private var input = ""
    @State private var sending = false
    @State private var conversationId: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(messages) { m in
                                HStack {
                                    if m.mine { Spacer() }
                                    Text(m.text)
                                        .padding(10)
                                        .background(m.mine ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.15))
                                        .foregroundStyle(m.mine ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                    if !m.mine { Spacer() }
                                }
                                .id(m.id)
                            }
                        }
                        .padding()
                    }
                    .onChange(of: messages.count) { _, _ in
                        if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal)
                }
                HStack {
                    TextField("说点什么…", text: $input, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: sending ? "hourglass" : "paperplane.fill")
                    }
                    .disabled(sending || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
            }
            .navigationTitle("对话")
        }
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        messages.append(ChatMessage(mine: true, text: text))
        sending = true
        defer { sending = false }
        do {
            var body: [String: Any] = ["text": text]
            if let conversationId { body["conversation_id"] = conversationId }
            let res: ChatReply = try await session.api().post("/v1/chat", json: body, as: ChatReply.self)
            if let cid = res.conversationId, !cid.isEmpty { conversationId = cid }
            messages.append(ChatMessage(mine: false, text: res.reply ?? "（没有回复）"))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
