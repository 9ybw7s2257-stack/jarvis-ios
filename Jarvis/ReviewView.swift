import SwiftUI

/// 「回顾」页：日期切换 + 当天总结 + 半小时小结 + 原始转写（点进详情）
///
/// 2026-12-02 重写：原来用 DisclosureGroup + 深层嵌套，
/// Swift 编译器直接"type-check in reasonable time"超时（连报三次）。
/// 现在全部拍平成 List + NavigationLink，子视图独立成 struct。
struct ReviewView: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var inbox: AudioInbox

    @State private var day: String = ReviewHelper.today()
    @State private var notes: [NoteItem] = []
    @State private var segments: [SegmentItem] = []
    @State private var review: ReviewResponse?
    @State private var total = 0
    @State private var loading = false
    @State private var errorText: String?
    @State private var offline = false

    var body: some View {
        NavigationStack {
            List {
                dateRow
                if offline {
                    Section {
                        Text("离线模式 · 显示手机本地副本（不含服务器小结）")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if let msg = errorText {
                    Section { Text(msg).font(.footnote).foregroundStyle(.red) }
                }
                summarySection
                analysisSection
                notesSection
                rawSection
                actionSection
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(DS.canvas)
            .navigationTitle("回顾")
            .refreshable { await load() }
            .task { await load() }
            // 2026-12-05：加载提示只放导航栏，绝不覆盖日期区（之前把日期挡了一半）
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("前一天") { shift(-1) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        if loading { ProgressView().scaleEffect(0.7) }
                        Button("后一天") { shift(1) }
                    }
                }
            }
        }
    }

    // MARK: - 日期

    private var dateRow: some View {
        Section {
            HStack(spacing: 14) {
                Button { shift(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.18))
                        .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(day)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Text(offline ? "离线 · 本地副本" : "AI 已整理")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Button { shift(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.18))
                        .clipShape(Circle())
                }
            }
            .padding(16)
            .background(DS.heroGradient)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // MARK: - 总结

    private var summarySection: some View {
        Section("当天总结") {
            if let text = review?.summary, text.isEmpty == false {
                Text(text).font(.callout)
            } else {
                Text("这一天还没有总结").font(.footnote).foregroundStyle(.secondary)
                Button("生成总结") { Task { await build() } }
            }
        }
    }

    @ViewBuilder
    private var analysisSection: some View {
        if let result = review?.result {
            if let tasks = result.tasks, tasks.isEmpty == false {
                Section("待办") {
                    ForEach(tasks) { task in
                        Text(task.goal ?? "")
                    }
                }
            }
            if let decisions = result.decisions, decisions.isEmpty == false {
                Section("确定的事项") {
                    ForEach(decisions, id: \.self) { item in
                        Text(item)
                    }
                }
            }
            if let people = result.people, people.isEmpty == false {
                Section("提到的人") {
                    ForEach(people) { person in
                        PersonRow(name: person.name ?? "", topics: (person.topics ?? []).joined(separator: "、"))
                    }
                }
            }
            if let insights = result.insights, insights.isEmpty == false {
                Section("洞察") {
                    ForEach(insights, id: \.self) { item in
                        Text(item)
                    }
                }
            }
        }
    }

    // MARK: - 半小时小结

    private var notesSection: some View {
        Section("半小时小结") {
            if notes.isEmpty {
                Text("这一天还没有小结").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(notes) { note in
                    NoteRow(slot: note.slot ?? "", summary: note.summary ?? "")
                }
            }
        }
    }

    // MARK: - 原始转写

    private var rawSection: some View {
        Section("原始转写") {
            if segments.isEmpty {
                Text("没有转写").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(hourGroups, id: \.key) { group in
                    NavigationLink {
                        HourSegmentsView(hour: group.key, items: group.items)
                    } label: {
                        Text(ReviewHelper.hourLabel(group.key, group.items.count))
                    }
                }
            }
        }
    }

    private var actionSection: some View {
        Section {
            Button("立即总结最近 30 分钟") { Task { await summarizeNow() } }
            Button("重新生成当天总结") { Task { await build() } }
        }
    }

    // MARK: - 数据

    private var hourGroups: [HourGroup] {
        var buckets: [Int: [SegmentItem]] = [:]
        for seg in segments {
            guard let hour = ReviewHelper.hour(seg.startedAt) else { continue }
            buckets[hour, default: []].append(seg)
        }
        return buckets.keys.sorted().map { HourGroup(key: $0, items: buckets[$0] ?? []) }
    }

    private func shift(_ delta: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let base = ReviewHelper.parse(day)
        guard let next = cal.date(byAdding: .day, value: delta, to: base) else { return }
        let nextDay = ReviewHelper.format(next)
        NSLog("[jarvis] review shift %@ -> %@", day, nextDay)
        day = nextDay
        Task { await load() }
    }

    private func load() async {
        let wanted = day
        loading = true
        // 先把本地这一天的记录铺上去：切天立刻有内容，不再干等网络
        let local = localSegments().filter { !($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        await MainActor.run {
            if wanted == day {
                segments = local
                total = local.count
            }
        }
        // 回顾页要快：网络最多等 6 秒，超时就按离线展示
        let api = APIClient(server: session.server, token: session.token,
                            backup: session.backupServer, timeout: 6)
        // 分段数据量大（一天上千条），单独给更长超时，避免被 6 秒误判离线
        let segAPI = APIClient(server: session.server, token: session.token,
                               backup: session.backupServer, timeout: 25)
        defer { Task { @MainActor in loading = false } }
        if wanted != day { return }

        let notesResp = try? await api.get("/v1/rec/notes?day=\(wanted)", as: NotesResponse.self)
        let segResp = try? await segAPI.get("/v1/rec/segments?day=\(wanted)&limit=2000", as: SegmentsResponse.self)

        // 服务器不通（断网/服务挂）→ 回退到手机本地副本，保证"回顾"永远能看
        if notesResp == nil && segResp == nil {
            offline = true
            notes = []
            // 之前已经加载过服务器数据就保留，别因为一次超时把整页清空
            if segments.isEmpty { segments = local; total = local.count }
            errorText = segments.isEmpty ? "离线，且本地没有这一天的记录" : nil
            return
        }
        offline = false
        notes = notesResp?.notes ?? []
        segments = (segResp?.segments ?? local).filter { !($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        total = segResp?.total ?? segments.count

        let got = try? await api.get("/v1/rec/review?day=\(day)", as: ReviewResponse.self)
        if let got {
            review = got
            errorText = nil
        } else {
            _ = try? await api.post("/v1/rec/summarize", json: ["day": day], as: NoteNowResponse.self)
            let retry = try? await api.get("/v1/rec/review?day=\(day)", as: ReviewResponse.self)
            review = retry
            errorText = retry == nil ? "生成失败，稍后再试" : nil
        }
    }

    /// 本地副本：手机收到的转写（不依赖手表连接、不依赖网络）
    private func localSegments() -> [SegmentItem] {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let wanted = day
        return inbox.items(onDay: wanted)
            .map { SegmentItem(seq: $0.seq, startedAt: ISO8601DateFormatter().string(from: $0.at), text: $0.text) }
    }

    private func build() async {
        _ = try? await session.api().post("/v1/rec/summarize",
                                          json: ["day": day, "force": true],
                                          as: NoteNowResponse.self)
        await load()
    }

    private func summarizeNow() async {
        _ = try? await session.api().post("/v1/rec/note/now",
                                          json: ["minutes": 30],
                                          as: NoteNowResponse.self)
        await build()
    }
}

// MARK: - 子视图（独立 struct，避免深层类型推断）

struct HourGroup {
    let key: Int
    let items: [SegmentItem]
}

struct PersonRow: View {
    let name: String
    let topics: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if topics.isEmpty == false {
                Text(topics).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct NoteRow: View {
    let slot: String
    let summary: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(slot).font(.caption).foregroundStyle(.secondary)
            Text(summary)
        }
    }
}

/// 某一小时的原文（点进来才显示）
struct HourSegmentsView: View {
    @EnvironmentObject var inbox: AudioInbox
    let hour: Int
    let items: [SegmentItem]

    @State private var expanded: Int64?

    private var blocks: [SpeechBlock] { groupBlocks(items) }

    var body: some View {
        List {
            ForEach(blocks) { b in
                if expanded == b.id {
                    // 手动拆开：逐条显示原始片段
                    ForEach(items.filter { b.seqs.contains($0.seq ?? -1) }) { seg in
                        SegRow(time: ReviewHelper.hhmm(seg.startedAt),
                               text: ReviewHelper.segText(seg.text),
                               localAudio: inbox.audioURL(near: ReviewHelper.date(fromISO: seg.startedAt) ?? Date()),
                               seq: seg.seq,
                               date: ReviewHelper.date(fromISO: seg.startedAt))
                    }
                } else {
                    SegRow(time: ReviewHelper.hhmm(b.startedAt),
                           text: b.text,
                           localAudio: inbox.audioURL(near: ReviewHelper.date(fromISO: b.startedAt) ?? Date()),
                           seq: b.id,
                           date: ReviewHelper.date(fromISO: b.startedAt))
                        .contextMenu {
                            if b.seqs.count > 1 {
                                Button("拆成 \(b.seqs.count) 条") { expanded = b.id }
                            }
                            Button("复制这段文字") { UIPasteboard.general.string = b.text }
                        }
                }
            }
        }
        .navigationTitle(ReviewHelper.hourOnly(hour))
    }
}

struct SpeechBlock: Identifiable {
    let id: Int64          // 第一段的 seq
    let seqs: [Int64]
    let text: String
    let startedAt: String?
}

func groupBlocks(_ segs: [SegmentItem], gap: TimeInterval = 4) -> [SpeechBlock] {
    var out: [SpeechBlock] = []
    var cur: [SegmentItem] = []
    let df = ISO8601DateFormatter()
    df.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func flush() {
        guard let first = cur.first else { return }
        out.append(SpeechBlock(id: first.seq ?? 0,
                               seqs: cur.compactMap { $0.seq },
                               text: cur.map { ($0.text ?? "").trimmingCharacters(in: .whitespaces) }.joined(),
                               startedAt: first.startedAt))
        cur = []
    }
    for seg in segs {
        let t = (seg.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { continue }
        guard let d = df.date(from: seg.startedAt ?? "") ?? ReviewHelper.date(fromISO: seg.startedAt) else {
            cur.append(seg); continue
        }
        if let last = cur.last, let ld = df.date(from: last.startedAt ?? "") ?? ReviewHelper.date(fromISO: last.startedAt) {
            if d.timeIntervalSince(ld) > gap { flush() }
        }
        cur.append(seg)
    }
    flush()
    return out
}

struct SegRow: View {
    @EnvironmentObject var inbox: AudioInbox
    let time: String
    let text: String
    var localAudio: URL? = nil
    var seq: Int64? = nil
    var date: Date? = nil

    @State private var remote: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .leading)
                Text(text).font(.callout)
            }
            if let url = localAudio ?? remote {
                AudioClipBar(url: url)
            }
        }
        .task {
            // 本地没有就试着从服务器拿（专业版开了"音频存服务器"才有）
            if localAudio == nil, let seq, let date {
                remote = await inbox.serverAudioURL(seq: seq, date: date)
            }
        }
    }
}

// MARK: - 工具

enum ReviewHelper {
    static func today() -> String { format(Date()) }

    private static func makeFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        return f
    }

    static func format(_ date: Date) -> String {
        return makeFormatter().string(from: date)
    }

    static func parse(_ text: String) -> Date {
        return makeFormatter().date(from: text) ?? Date()
    }

    static func date(fromISO text: String?) -> Date? { parseISO(text) }

    static func hour(_ iso: String?) -> Int? {
        guard let date = parseISO(iso) else { return nil }
        return Calendar.current.component(.hour, from: date)
    }

    static func hourOnly(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    static func hourLabel(_ hour: Int, _ count: Int) -> String {
        let start = String(format: "%02d:00", hour)
        let end = String(format: "%02d:00", hour + 1)
        return start + " - " + end + "（\(count) 段）"
    }

    static func hhmm(_ iso: String?) -> String {
        guard let date = parseISO(iso) else { return "" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.timeZone = .current
        return f.string(from: date)
    }

    static func segText(_ text: String?) -> String {
        guard let text else { return "（空）" }
        return text.isEmpty ? "（空）" : text
    }

    private static func parseISO(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }
}
