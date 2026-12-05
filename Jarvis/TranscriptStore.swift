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
    /// 落盘用后台队列 + 0.8 秒合并写：补转时一次几百条 append，
    /// 原来每条都整文件重写（O(n²)），主线程直接卡死（2026-12-04 用户反馈）
    private let ioQueue = DispatchQueue(label: "jarvis.store.io", qos: .utility)
    private var saveWork: DispatchWorkItem?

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
        if items.count > 20000 { items.removeFirst(items.count - 20000) }
        scheduleSave()
        return it
    }

    /// 服务器复核得到更完整的文本时，替换本地这条
    func updateText(_ id: String, text: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        items[i].text = t
        scheduleSave()
    }

    func markUploaded(_ id: String) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].uploaded = true
            scheduleSave()
        }
    }

    func toggleStar(_ id: String) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].starred.toggle()
            scheduleSave()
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

    /// 合并写：0.8 秒内的多次改动只写一次，且写到后台队列
    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.items
            self.ioQueue.async {
                let enc = JSONEncoder()
                enc.dateEncodingStrategy = .iso8601
                let lines = snapshot.compactMap { try? enc.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
                try? lines.joined(separator: "\n").write(to: self.allFile, atomically: true, encoding: .utf8)
            }
        }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    private func rewrite() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let lines = items.compactMap { try? enc.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? lines.joined(separator: "\n").write(to: allFile, atomically: true, encoding: .utf8)
    }
}
