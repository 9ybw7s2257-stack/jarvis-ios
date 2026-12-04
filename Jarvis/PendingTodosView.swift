import SwiftUI

/// 等你看：待办卡片流（抄饭耳「等你看 1/6」）
/// 右滑 = 完成；左滑 = 稍后（推到明天）
struct PendingTodosView: View {
    @EnvironmentObject var session: Session
    @State private var tasks: [TaskItem] = []
    @State private var loading = false

    var body: some View {
        List {
            hero
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            if tasks.isEmpty {
                emptyCard
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(tasks) { t in
                    todoCard(t)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .leading) {
                            Button { Task { await setStatus(t, "done") } } label: {
                                Label("完成", systemImage: "checkmark")
                            }
                            .tint(.green)
                        }
                        .swipeActions(edge: .trailing) {
                            Button { Task { await snooze(t) } } label: {
                                Label("推到明天", systemImage: "clock.arrow.circlepath")
                            }
                            .tint(.orange)
                        }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(DS.canvas)
        .refreshable { await load() }
        .task { await load() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("等你看")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(tasks.count)")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                Text("件待办")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.8))
            }
            Text("右滑完成 · 左滑推到明天")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.heroGradient)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 30))
                .foregroundStyle(DS.blue)
            Text("都做完了").font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.ink)
            Text("今天没有待办").font(.system(size: 12)).foregroundStyle(DS.sub)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
    }

    private func todoCard(_ t: TaskItem) -> some View {
        DSCard {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    Task { await setStatus(t, "done") }
                } label: {
                    Image(systemName: "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(DS.blue)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 6) {
                    Text(t.goal)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DS.ink)
                    HStack(spacing: 6) {
                        if let due = t.dueAt, due.isEmpty == false {
                            DSChip(text: TaskRow.pretty(due), tone: .orange)
                        }
                        if let who = t.who, who == "me" {
                            DSChip(text: "我答应", tone: .green)
                        } else if let who = t.who, who == "other" {
                            DSChip(text: "别人答应", tone: .blue)
                        }
                    }
                }
                Spacer()
                Menu {
                    Button("完成") { Task { await setStatus(t, "done") } }
                    Button("推到明天") { Task { await snooze(t) } }
                    Button("忽略", role: .destructive) { Task { await setStatus(t, "cancelled") } }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(DS.sub)
                        .padding(6)
                }
            }
        }
    }

    private func load() async {
        loading = true
        defer { Task { @MainActor in loading = false } }
        if let resp = try? await session.api().get("/v1/tasks/today", as: TasksToday.self) {
            tasks = (resp.items ?? []).filter { ($0.status ?? "") != "done" && ($0.status ?? "") != "cancelled" }
        }
    }

    private func setStatus(_ t: TaskItem, _ status: String) async {
        _ = try? await session.api().post("/v1/tasks/\(t.id)/status", json: ["status": status], as: UploadAck.self)
        await load()
    }

    private func snooze(_ t: TaskItem) async {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        let f = ISO8601DateFormatter()
        _ = try? await session.api().post("/v1/tasks/\(t.id)/status",
                                          json: ["status": "waiting_time", "due_at": f.string(from: tomorrow)],
                                          as: UploadAck.self)
        await load()
    }
}
