import SwiftUI

/// 回顾页：分段小结 + 分析结果 + 原始转写
/// 数据来源（和网页控制台同一套接口）：
///   /v1/rec/notes    每 15 分钟小结
///   /v1/rec/review   当天总结（决定/待办/人物/洞察）
///   /v1/rec/segments 原始转写（分页）
struct ReviewView: View {
    @EnvironmentObject var session: Session

    @State private var day: String = ReviewView.today()
    @State private var notes: [NoteItem] = []
    @State private var segments: [SegmentItem] = []
    @State private var review: ReviewResponse?
    @State private var total = 0
    @State private var loading = false
    @State private var error: String?
    @State private var summarizing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DatePicker("日期", selection: Binding(
                        get: { ReviewView.parse(day) },
                        set: { day = ReviewView.format($0); Task { await load() } }
                    ), displayedComponents: .date)
                }

                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }

                if let summary = review?.summary, !summary.isEmpty {
                    Section("当天总结") {
                        Text(summary).font(.callout)
                    }
                }

                if let r = review?.result {
                    if let tasks = r.tasks, !tasks.isEmpty {
                        Section("待办（从转写抽取）") {
                            ForEach(tasks) { t in Text(t.goal ?? "") }
                        }
                    }
                    if let decisions = r.decisions, !decisions.isEmpty {
                        Section("确定的事项") { ForEach(decisions, id: \.self) { Text($0) } }
                    }
                    if let people = r.people, !people.isEmpty {
                        Section("提到的人") {
                            ForEach(people) { p in
                                VStack(alignment: .leading) {
                                    Text(p.name ?? "")
                                    if let topics = p.topics, !topics.isEmpty {
                                        Text(topics.joined(separator: "、"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if let insights = r.insights, !insights.isEmpty {
                        Section("洞察") { ForEach(insights, id: \.self) { Text($0) } }
                    }
                }

                Section("分段小结（每 15 分钟）") {
                    if notes.isEmpty {
                        Text("这一天还没有小结").foregroundStyle(.secondary)
                    } else {
                        ForEach(notes) { n in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(n.slot ?? "").font(.caption).foregroundStyle(.secondary)
                                Text(n.summary ?? "")
                            }
                        }
                    }
                }

                Section("原始转写（共 \(total) 段）") {
                    if segments.isEmpty {
                        Text("没有转写").foregroundStyle(.secondary)
                    } else {
                        ForEach(segments) { s in
                            HStack(alignment: .top, spacing: 8) {
                                Text(ReviewView.hhmm(s.startedAt))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 42, alignment: .leading)
                                Text(s.text?.isEmpty == true ? "（空）" : (s.text ?? ""))
                                    .font(.callout)
                            }
                        }
                    }
                }
            }
            .navigationTitle("回顾")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await summarizeNow() }
                    } label: {
                        if summarizing { ProgressView() } else { Text("立即总结") }
                    }
                    .disabled(summarizing)
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .overlay { if loading { ProgressView() } }
        }
    }

    /// 立即总结：先把最近 30 分钟压成一条小结，再重建当天日报
    private func summarizeNow() async {
        summarizing = true
        defer { Task { @MainActor in summarizing = false } }
        let api = session.api()
        do {
            _ = try await api.post("/v1/rec/note/now", json: ["minutes": 30], as: NoteNowResponse.self)
            _ = try await api.post("/v1/rec/summarize", json: ["force": true], as: NoteNowResponse.self)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let api = session.api()
        do {
            async let n: NotesResponse = api.get("/v1/rec/notes?day=\(day)", as: NotesResponse.self)
            async let s: SegmentsResponse = api.get("/v1/rec/segments?day=\(day)&limit=500", as: SegmentsResponse.self)
            notes = (try await n).notes ?? []
            let seg = try await s
            segments = seg.segments ?? []
            total = seg.total ?? segments.count
            review = try? await api.get("/v1/rec/review?day=\(day)", as: ReviewResponse.self)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func today() -> String { format(Date()) }

    static func format(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func parse(_ s: String) -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s) ?? Date()
    }

    /// 服务器返回的是带时区的 ISO 时间（如 2026-12-01T04:33:00+00:00）。
    /// 之前直接截取字符串第 11-16 位 → 显示的是 UTC 时间，比北京时间慢 8 小时。
    /// 现在正确解析后按**本地时区**格式化。
    static func hhmm(_ iso: String?) -> String {
        guard let iso else { return "" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var d = f.date(from: iso)
        if d == nil {
            f.formatOptions = [.withInternetDateTime]
            d = f.date(from: iso)
        }
        guard let date = d else {
            // 兜底：没有时区信息时按字符串截取
            return iso.count >= 16 ? String(Array(iso)[11..<16]) : ""
        }
        let out = DateFormatter()
        out.dateFormat = "HH:mm"
        out.timeZone = .current
        return out.string(from: date)
    }
}
