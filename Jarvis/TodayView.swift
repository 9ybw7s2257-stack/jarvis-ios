import SwiftUI
import Combine

/// 「今天」页 —— 抄腕听/腕记的范式，再做三点超越：
///  1. 要点自动刷新（服务器每 30 分钟生成）
///  2. 静默时段也占位显示（时间连续不断档）
///  3. 每段可标星、可展开原文
struct TodayView: View {
    @EnvironmentObject var session: Session
    @ObservedObject var inbox: AudioInbox
    @ObservedObject var ble: BleAudioCentral

    @State private var notes: [NoteItem] = []
    @State private var review: ReviewResponse?
    @State private var segments: [SegmentItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var tasks: [TaskItem] = []

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var todayText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: Date())
    }

    /// 今天录了多久（按句子的时间跨度估算）
    private var spanText: String {
        let items = inbox.todayItems()
        guard let first = items.first?.at, let last = items.last?.at else { return "还没有录音" }
        let mins = max(0, Int(last.timeIntervalSince(first) / 60))
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h) 小时 \(m) 分钟" : "\(m) 分钟"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    statsRow
                    if let err = error {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                    if loading && inbox.todayCount == 0 {
                        SkeletonCard(lines: 3)
                        SkeletonCard(lines: 2)
                    }
                    tasksCard
                    keyPointsCard
                    timeline
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("今天")
            .navigationBarTitleDisplayMode(.large)
            .refreshable { await load() }
            .task {
                await load()
                await loadTasks()
            }
            .onReceive(timer) { _ in Task { await load() } }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(todayText).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                recordingPill
            }
            Text(spanText).font(.title3).bold()
        }
        .padding(.top, 4)
    }

    private var recordingText: String {
        ble.watchRecording ? "录音中" : "未在录音"
    }

    private var recordingPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ble.watchRecording ? Color.red : Color.gray)
                .frame(width: 8, height: 8)
            Text(recordingText)
                .font(.caption).bold()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ble.watchRecording ? Color.red.opacity(0.12) : Color.gray.opacity(0.12))
        .clipShape(Capsule())
    }

    private var statsRow: some View {
        HStack(spacing: 10) {
            statCard(value: "\(inbox.todayCount)", label: "句", icon: "text.bubble")
            statCard(value: ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—", label: "手表电量", icon: "battery.75")
            statCard(value: "\(notes.count)", label: "段小结", icon: "list.bullet.rectangle")
        }
    }

    private func statCard(value: String, label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 要点卡

    private var tasksCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "checklist").foregroundStyle(.blue)
                Text("待办").font(.headline)
                Spacer()
                Text(String(tasks.count)).font(.caption).foregroundStyle(.secondary)
            }
            if tasks.isEmpty {
                Text("还没有待办").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(tasks.prefix(6)) { t in
                    TaskRow(goal: t.goal, due: t.dueAt ?? "", status: t.status ?? "")
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var keyPointsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("今天的要点").font(.headline)
                Spacer()
                Button {
                    Task { await summarizeNow() }
                } label: {
                    if loading { ProgressView().scaleEffect(0.8) } else { Text("更新").font(.caption) }
                }
                .disabled(loading)
            }

            if let r = review?.result {
                let tasks = r.tasks ?? []
                if let summary = review?.summary, !summary.isEmpty {
                    Text(summary).font(.callout)
                }
                ForEach(tasks) { t in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "circle").font(.caption).foregroundStyle(.secondary)
                        Text(t.goal ?? "").font(.callout)
                    }
                }
            } else if let s = notes.last?.summary, !s.isEmpty {
                Text(s).font(.callout)
            } else {
                Text("还没有要点。说几句话，半小时后自动生成，也可以点「更新」。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 时间线

    private var timeline: some View {
        let groups = inbox.hourlyToday()
        return VStack(alignment: .leading, spacing: 10) {
            Text("时间线").font(.headline)
            if groups.isEmpty {
                Text("今天还没有内容。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.hour) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.hourLabel(g.hour)).font(.caption).foregroundStyle(.secondary)
                    let note = notes.first { ($0.slot ?? "").hasPrefix(String(format: "%02d:", g.hour)) }
                    if let summary = note?.summary, !summary.isEmpty {
                        NavigationLink {
                            SegmentDetailView(hour: g.hour, items: g.items, summary: summary, inbox: inbox)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(summary).font(.callout).lineLimit(3)
                                Text(Self.countText(g.items.count) + " 句 · 点击查看原文")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    } else {
                        HStack {
                            Text(Self.countText(g.items.count) + " 句").font(.caption)
                            Spacer()
                            Text("等小结").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
    }

    // MARK: - 数据

    static func hourLabel(_ h: Int) -> String {
        let a = String(format: "%02d:00", h)
        let b = String(format: "%02d:00", h + 1)
        return a + " - " + b
    }

    static func countText(_ n: Int) -> String { String(n) }

    private func loadTasks() async {
        if let t = try? await session.api().get("/v1/tasks/today", as: TasksToday.self) {
            tasks = (t.items ?? []).filter { ($0.status ?? "") != "done" }
        }
    }

    private func load() async {
        let api = session.api()
        do {
            async let n: NotesResponse = api.get("/v1/rec/notes", as: NotesResponse.self)
            notes = (try await n).notes ?? []
        } catch {
            notes = []
        }
        do {
            review = try await api.get("/v1/rec/review", as: ReviewResponse.self)
            error = nil
        } catch {
            // 404 很常见（今天还没生成），不算错误
            review = nil
        }
    }

    private func summarizeNow() async {
        loading = true
        defer { Task { @MainActor in loading = false } }
        let api = session.api()
        _ = try? await api.post("/v1/rec/note/now", json: ["minutes": 30], as: NoteNowResponse.self)
        _ = try? await api.post("/v1/rec/summarize", json: ["force": true], as: NoteNowResponse.self)
        await load()
    }
}

/// 一小时详情：摘要在上，原文折叠在下
struct SegmentDetailView: View {
    let hour: Int
    let items: [TranscriptStore.Item]
    let summary: String
    @ObservedObject var inbox: AudioInbox

    var body: some View {
        List {
            Section("小结") { Text(summary) }
            Section("原文（\(items.count) 句）") {
                ForEach(items) { it in
                    HStack(alignment: .top, spacing: 8) {
                        Text(Self.hhmm(it.at)).font(.caption2).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
                        Text(it.text).font(.callout)
                        Spacer()
                        Button {
                            inbox.store.toggleStar(it.id)
                        } label: {
                            Image(systemName: it.starred ? "star.fill" : "star")
                                .foregroundStyle(it.starred ? .yellow : .gray)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle("\(hour):00 - \(hour + 1):00")
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}


/// 同样拆成独立 struct，避免深层 ViewBuilder 类型推断超时
struct DetailRow: View {
    let time: String
    let text: String
    let starred: Bool
    let onStar: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            Text(text).font(.callout)
            Spacer()
            Button(action: onStar) {
                Image(systemName: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? Color.yellow : Color.gray)
            }
            .buttonStyle(.borderless)
        }
    }
}
