import SwiftUI
import Charts
import Combine

/// 「今天」页 —— 卡片流 + 重点/待办/时段：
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
                    TodayContextCard()
                    hourlyChart
                    tasksCard
                    keyPointsCard
                    timeline
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(DS.canvas)
            .navigationTitle("今天")
            .navigationBarTitleDisplayMode(.large)
            .refreshable { await load() }
            .refreshable {
                await inbox.backfill(days: 7)
                await load()
                await loadTasks()
            }
            .task {
                await load()
                await loadTasks()
            }
            .onReceive(timer) { _ in Task { await load() } }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(todayText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text(spanText)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                }
                Spacer()
                recordingPill
            }
            HStack(spacing: 10) {
                statPill(icon: "text.bubble", value: "\(inbox.todayCount)", label: "句")
                statPill(icon: "list.bullet.rectangle", value: "\(notes.count)", label: "段小结")
                statPill(icon: "battery.75", value: ble.watchBattery >= 0 ? "\(ble.watchBattery)%" : "—", label: "表电量")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.heroGradient)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.top, 6)
    }

    private func statPill(icon: String, value: String, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(value).font(.system(size: 14, weight: .bold))
            Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.16))
        .clipShape(Capsule())
    }

    private var recordingText: String {
        ble.watchRecording ? "录音中" : (ble.watchPaused ? "已暂停" : "未在录音")
    }

    private var recordingPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ble.watchRecording ? Color.red : (ble.watchPaused ? Color.orange : Color.gray))
                .frame(width: 8, height: 8)
            Text(recordingText)
                .font(.caption).bold()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ble.watchRecording ? Color.red.opacity(0.12) : (ble.watchPaused ? Color.orange.opacity(0.12) : Color.gray.opacity(0.12)))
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

    // MARK: - 今日分布图（Apple Charts，无第三方依赖）

    private var hourlyChart: some View {
        let data = hourlyCounts
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "chart.bar.fill").foregroundStyle(.blue)
                Text("今天说了多少").font(.headline)
            }
            if data.isEmpty {
                Text("还没有数据").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart(data) { d in
                    BarMark(
                        x: .value("时段", String(format: "%02d", d.hour)),
                        y: .value("句", d.count)
                    )
                    .foregroundStyle(Color.blue.gradient)
                    .cornerRadius(4)
                }
                .chartYAxis(.hidden)
                .frame(height: 110)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private struct HourCount: Identifiable {
        let hour: Int
        let count: Int
        var id: Int { hour }
    }

    private var hourlyCounts: [HourCount] {
        var buckets: [Int: Int] = [:]
        for item in inbox.todayItems() {
            let h = Calendar.current.component(.hour, from: item.at)
            buckets[h, default: 0] += 1
        }
        return buckets.keys.sorted().map { HourCount(hour: $0, count: buckets[$0] ?? 0) }
    }

    private func todoCount(for hour: Int) -> Int {
        let cal = Calendar.current
        return tasks.filter { t in
            guard let due = t.dueAt, due.isEmpty == false,
                  let d = TaskRow.parse(due) else { return false }
            return cal.component(.hour, from: d) == hour
        }.count
    }

    private var tasksCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "checklist").foregroundStyle(.blue)
                Text("待办").font(.headline)
                Spacer()
                Text("\(tasks.count)").font(.caption).foregroundStyle(.secondary)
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
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("时段").font(.headline)
                Spacer()
                Text("\(groups.count) 段").font(.caption).foregroundStyle(.secondary)
            }
            if groups.isEmpty {
                Text("今天还没有内容。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.hour) { g in
                let note = notes.first { ($0.slot ?? "").hasPrefix(String(format: "%02d:", g.hour)) }
                NavigationLink {
                    SegmentDetailView(hour: g.hour,
                                      items: g.items,
                                      summary: note?.summary ?? "",
                                      inbox: inbox)
                } label: {
                    TimeSlotCard(hour: g.hour,
                                  items: g.items,
                                  todoCount: todoCount(for: g.hour),
                                  isMeeting: note?.kind == "meeting")
                }
                .buttonStyle(.plain)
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

    @State private var highlighted: String?

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if summary.isEmpty == false {
                    Section("小结") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(summary)
                                .font(.callout)
                            HStack(spacing: 6) {
                                Image(systemName: "hand.tap")
                                Text("点下面的原文可定位到对应句子")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Section("跳到原话") {
                        ForEach(sentences, id: \.self) { s in
                            Button {
                                jump(to: s, proxy: proxy)
                            } label: {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "quote.opening")
                                        .font(.caption2)
                                        .foregroundStyle(.blue)
                                    Text(s)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("原文（\(items.count) 句）") {
                    ForEach(items) { it in
                        DetailRow(time: Self.hhmm(it.at),
                                  text: it.text,
                                  starred: it.starred,
                                  highlighted: highlighted == it.id,
                                  audioURL: inbox.audioURL(near: it.at),
                                  onStar: { inbox.store.toggleStar(it.id) })
                            .id(it.id)
                    }
                }
            }
        }
        .navigationTitle("\(hour):00 - \(hour + 1):00")
    }

    /// 把小结按中文标点切成短句，作为「结论」
    private var sentences: [String] {
        summary
            .split(whereSeparator: { "。！？；，".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 6 }
            .map { String($0) }
    }

    /// 找到与该结论最相似的原文行（字符二元组重合最多），滚过去并高亮
    private func jump(to sentence: String, proxy: ScrollViewProxy) {
        let target = Self.bigrams(sentence)
        var best: (id: String, score: Int)?
        for it in items {
            let score = target.intersection(Self.bigrams(it.text)).count
            if best == nil || score > best!.score {
                best = (it.id, score)
            }
        }
        guard let b = best, b.score > 0 else { return }
        withAnimation {
            proxy.scrollTo(b.id, anchor: .center)
            highlighted = b.id
        }
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count > 1 else { return [] }
        var out = Set<String>()
        for i in 0..<(chars.count - 1) {
            out.insert(String([chars[i], chars[i + 1]]))
        }
        return out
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
    var highlighted: Bool = false
    var audioURL: URL? = nil
    let onStar: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.callout)
                if let url = audioURL {
                    AudioClipBar(url: url)
                }
            }
            Spacer()
            Button(action: onStar) {
                Image(systemName: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? Color.yellow : Color.gray)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 3)
        .listRowBackground(highlighted ? Color.blue.opacity(0.10) : Color.clear)
    }
}
