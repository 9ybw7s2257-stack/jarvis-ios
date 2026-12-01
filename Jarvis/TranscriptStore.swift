import Foundation

/// 手机本地转写仓库（2026-12-01）
///
/// 为什么必须有：手表录音 → 手机 ASR 这条链路要能**完全离线工作**。
/// 之前识别完就 POST 服务器，没网时文字直接丢了；现在：
///   1. 每条先落本地（transcripts.jsonl），App 里能立刻看到
///   2. 服务器可达时再同步（pending.jsonl 记录未同步的）
///   3. 同步成功后从 pending 里删掉
final class TranscriptStore {

    struct Item: Codable, Identifiable {
        let id: String          // 用 seq（时间戳秒）保证唯一
        let seq: Int64
        let at: Date
        let text: String
        var uploaded: Bool
    }

    private let dir: URL
    private let allFile: URL
    private let lock = NSLock()
    private(set) var items: [Item] = []

    init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = base
        allFile = base.appendingPathComponent("transcripts.jsonl")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: allFile),
              let s = String(data: data, encoding: .utf8) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        items = s.split(separator: "\n").compactMap {
            try? dec.decode(Item.self, from: Data($0.utf8))
        }
    }

    func append(seq: Int64, text: String) -> Item {
        lock.lock(); defer { lock.unlock() }
        let it = Item(id: String(seq), seq: seq, at: Date(), text: text, uploaded: false)
        items.append(it)
        if items.count > 500 { items.removeFirst(items.count - 500) }
        rewrite()
        return it
    }

    func markUploaded(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].uploaded = true
            rewrite()
        }
    }

    var pending: [Item] {
        lock.lock(); defer { lock.unlock() }
        return items.filter { !$0.uploaded }
    }

    private func rewrite() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let lines = items.compactMap { try? enc.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? lines.joined(separator: "\n").write(to: allFile, atomically: true, encoding: .utf8)
    }
}
