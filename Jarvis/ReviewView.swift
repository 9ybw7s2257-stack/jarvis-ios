import SwiftUI

/// 「回顾」页：日期切换 + 当天总结 + 半小时小结 + 原始转写（折叠）
struct ReviewView: View {
    @EnvironmentObject var session: Session

    @State private var day: String = ReviewView.format(Date())
    @State private var notes: [NoteItem] = []
    @State private var segments: [SegmentItem] = []
    @State private var review: ReviewResponse?
    @State private var total = 0
    @State private var loading = false
    @State private var error: String?
    @State private var expanded: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                        Spacer()
                        DatePicker("", selection: Binding(
                            get: { ReviewView.parse(day) },
                            set: { day = ReviewView.format($0); Task { await load() } }
                        ), displayedComponents: .date)
                        .labelsHidden()
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    }
                }

                if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }

                if let summary = review?.summary, !summary.isEmpty {
                    Section("当天总结") { Text(summary).font(.callout) }
                } else {
                    Section("当天总结") {
                        Text("这一天还没有总结").font(.footnote).foregroundStyle(.secondary)
                        Button("生成总结") { Task { await build() } }
                    }
                }

                if let r = review?.result {
                    if let tasks = r.tasks, !tasks.isEmpty {
                        Section("待办") { ForEach(tasks) { Text($0.goal ?? "") } }
                    }
                    if let decisions = r.decisions, !decisions.isEmpty {
                        Section("确定的事项") { ForEach(decisions, id: \.self) { Text($0) } }
                    }
                    if let people = r.people, !people.isEmpty {
                        Section("提到的人") {
                            ForEach(people) { p in
                                VStack(alignment: .leading) {
                                    Text(p.name ?? "")
                                    if let t = p.topics, !t.isEmpty {
                                        Text(t.joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if let insights = r.insights, !insights.isEmpty {
                        Section("洞察") { ForEach(insights, id: \.self) { Text($0) } }
                    }
                }

                Section("半小时小结（\(notes.count) 段）") {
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

                Section("原始转写（\(total) 段，点击展开）") {
                    if segments.isEmpty {
                        Text("没有转写").foregroundStyle(.secondary)
                    } else {
                        ForEach(hourGroups, id: \.key) { g in
                            DisclosureGroup(isExpanded: Binding(
                                get: { expanded.contains(g.key) },
                                set: { v in if v { expanded.insert(g.key) } else { expanded.remove(g.key) } }
                            )) {
                                ForEach(g.items) { s in
                                    ReviewSegmentRow(time: ReviewView.hhmm(s.startedAt),
                                                     text: ReviewView.segText(s.text))
                                }
                            } label: {
                                Text(ReviewView.hourLabel(g.key, g.items.count)).font(.callout)
                            }
                        }
                    }
                }

                Section {
                    Button("立即总结最近 30 分钟") { Task { await summarizeNow() } }
                    Button("重新生成当天总结") { Task { await build() } }
                }
            }
            .navigationTitle("回顾")
            .refreshable { await load() }
            .task { await load() }
            .overlay { if loading { ProgressView() } }
        }
    }

    private var hourGroups: [(key: Int, items: [SegmentItem])] {
        var buckets: [Int: [SegmentItem]] = [:]
        for s in segments {
            guard let h = ReviewView.hour(s.startedAt) else { continue }
            buckets[h, default: []].append(s)
        }
        return buckets.keys.sorted().map { ($0, buckets[$0]!) }
    }

    private func shift(_ d: Int) {
        let base = ReviewView.parse(day)
        if let n = Calendar.current.date(byAdding: .day, value: d, to: base) {
            day = ReviewView.format(n)
            Task { await load() }
        }
    }

    private func load() async {
        loading = true
        defer { Task { @MainActor in loading = false } }
        let api = session.api()
        notes = ((try? await api.get("/v1/rec/notes?day=\(day)", as: NotesResponse.self))?.notes) ?? []
        let seg = try? await api.get("/v1/rec/segments?day=\(day)&limit=500", as: SegmentsResponse.self)
        segments = seg?.segments ?? []
        total = seg?.total ?? segments.count

        do {
            review = try await api.get("/v1/rec/review?day=\(day)", as: ReviewResponse.self)
            error = nil
        } catch {
            // 404 = 还没生成，自动生成一次再取
            _ = try? await api.post("/v1/rec/summarize", json: ["day": day], as: NoteNowResponse.self)
            review = try? await api.get("/v1/rec/review?day=\(day)", as: ReviewResponse.self)
            self.error = review == nil ? "生成失败，稍后再试" : nil
        }
    }

    private func build() async {
        let api = session.api()
        _ = try? await api.post("/v1/rec/summarize", json: ["day": day, "force": true], as: NoteNowResponse.self)
        await load()
    }

    private func summarizeNow() async {
        let api = session.api()
        _ = try? await api.post("/v1/rec/note/now", json: ["minutes": 30], as: NoteNowResponse.self)
        await build()
    }

    /// 复杂插值会让 Swift 类型检查超时（2026-12-02 实测），先拼好再传 Text。
    static func hourLabel(_ h: Int, _ n: Int) -> String {
        let a = String(format: "%02d:00", h)
        let b = String(format: "%02d:00", h + 1)
        return a + " - " + b + "（" + String(n) + " 段）"
    }

    static func segText(_ t: String?) -> String {
        guard let t else { return "（空）" }
        return t.isEmpty ? "（空）" : t
    }

    static func format(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }

    static func parse(_ s: String) -> Date {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.date(from: s) ?? Date()
    }

    static func hour(_ iso: String?) -> Int? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var d = f.date(from: iso)
        if d == nil { f.formatOptions = [.withInternetDateTime]; d = f.date(from: iso) }
        guard let date = d else { return nil }
        return Calendar.current.component(.hour, from: date)
    }

    static func hhmm(_ iso: String?) -> String {
        guard let iso else { return "" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var d = f.date(from: iso)
        if d == nil { f.formatOptions = [.withInternetDateTime]; d = f.date(from: iso) }
        guard let date = d else { return iso.count >= 16 ? String(Array(iso)[11..<16]) : "" }
        let out = DateFormatter(); out.dateFormat = "HH:mm"; out.timeZone = .current
        return out.string(from: date)
    }
}


/// 单独成 struct：SwiftUI 在深层嵌套里对 HStack+修饰符链做类型推断会超时
/// （2026-12-02 连续踩了三次），拆出来推断范围就局部了。
struct ReviewSegmentRow: View {
    let time: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            Text(text)
                .font(.callout)
        }
    }
}
