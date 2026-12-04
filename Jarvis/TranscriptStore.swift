import Foundation

/// 手机本地转写仓库
///
/// 关键点（2026-12-01 用户反馈）：
/// - **按句子存，不按秒切**：ASR 出来的碎片先拼成一句，遇到句号/问号才落一条
/// - 支持标星：标星条目永不自动清理
/// - 音频可选保留（默认 3 天，标星的保留）
final class TranscriptStore {

    struct Item: Codable, Identifiable {
        let id: String
        let seq: Int64
        let at: Date
        var text: String
        var uploaded: Bool
        var starred: Bool
    }

    private let base: URL
    private let allFile: URL
    private(set) var items: [Item] = []

    init() {
        base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        allFile = base.appendingPathComponent("transcripts.jsonl")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: allFile),
              let s = String(data: data, encoding: .utf8) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        items = s.split(separator: "\n").compactMap { try? dec.decode(Item.self, from: Data($0.utf8)) }
    }

    func contains(seq: Int64) -> Bool {
        items.contains { $0.seq == seq }
    }

    @discardableResult
    func append(text: String, at date: Date = Date(), seq: Int64? = nil) -> Item? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let s = seq ?? Int64(date.timeIntervalSince1970)
        let it = Item(id: String(s) + "-\(items.count)", seq: s, at: date, text: t, uploaded: false, starred: false)
        items.append(it)
        if items.count > 2000 { items.removeFirst(items.count - 2000) }
        rewrite()
        return it
    }

    func markUploaded(_ id: String) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].uploaded = true
            rewrite()
        }
    }

    func toggleStar(_ id: String) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].starred.toggle()
            rewrite()
        }
    }

    var pending: [Item] { items.filter { !$0.uploaded } }

    /// 按小时分组（本地时区），原始句子挂在组里
    func byHour(_ itemsToGroup: [Item]) -> [(hour: Int, items: [Item])] {
        let cal = Calendar.current
        var buckets: [Int: [Item]] = [:]
        for it in itemsToGroup {
            let h = cal.component(.hour, from: it.at)
            buckets[h, default: []].append(it)
        }
        return buckets.keys.sorted().map { ($0, buckets[$0]!.sorted { $0.at < $1.at }) }
    }

    private func rewrite() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let lines = items.compactMap { try? enc.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? lines.joined(separator: "\n").write(to: allFile, atomically: true, encoding: .utf8)
    }
}
