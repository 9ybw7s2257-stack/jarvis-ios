import SwiftUI

struct TodayView: View {
    @EnvironmentObject var session: Session
    @State private var today: TodayPayload?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
                if let today {
                    Section {
                        Text(today.headline ?? today.greeting ?? "今天")
                            .font(.headline)
                    }
                    Section("待办") {
                        let items = today.attention ?? []
                        if items.isEmpty {
                            Text("今天没有待办").foregroundStyle(.secondary)
                        } else {
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title ?? "").font(.body)
                                    if let due = item.dueAt {
                                        Text(Self.hhmm(due)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(session.spaceName.isEmpty ? "今天" : session.spaceName)
            .refreshable { await load() }
            .task { await load() }
            .overlay { if loading && today == nil { ProgressView() } }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            today = try await session.api().get("/v1/today", as: TodayPayload.self)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func hhmm(_ iso: String) -> String {
        // 2026-11-30T10:30:00+08:00 → 10:30
        guard iso.count >= 16 else { return "" }
        let s = Array(iso)
        return String(s[11..<16])
    }
}
