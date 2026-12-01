import Foundation
import Combine

/// BLE 收到的音频 → 本地 ASR → 本地留存 → 有网时同步服务器
///
/// 关键设计（2026-12-01 用户要求「出门不依赖服务器也能看实时转写」）：
/// - 转写结果**先存本地**（TranscriptStore），App 里立即可见
/// - 服务器不可达时**不丢文字**，标记为未同步，联网后批量补传
/// - 音频转完即删，不在手机长期留存
final class AudioInbox: ObservableObject {

    @Published var pending = 0            // 待转写音频数
    @Published var lastText = ""
    @Published var todayCount = 0
    @Published var syncedCount = 0

    let store = TranscriptStore()

    private let asr = PhoneASR()
    private var queue: [URL] = []
    private var meta: [URL: (name: String, ts: Int64)] = [:]
    private var api: APIClient?
    private var syncing = false

    func configure(api: APIClient) {
        self.api = api
        retryPending()
    }

    private func setMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func ingest(name: String, data: Data, wake: Bool, ts: Int64) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-ble", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        guard (try? data.write(to: url)) != nil else { return }
        meta[url] = (name: name, ts: ts)
        queue.append(url)
        setMain { [weak self] in self?.pending = self?.queue.count ?? 0 }
        drain()
    }

    private func drain() {
        guard let url = queue.first else { return }
        asr.transcribe(fileURL: url) { [weak self] text in
            guard let self else { return }
            self.finish(url: url, text: text)
        }
    }

    private func finish(url: URL, text: String?) {
        queue.removeFirst()
        setMain { [weak self] in self?.pending = self?.queue.count ?? 0 }
        defer {
            try? FileManager.default.removeItem(at: url)
            drain()
        }
        guard let text, !text.isEmpty, let m = meta[url] else { return }

        // ① 先落本地：离线也能看
        let seq = m.ts / 1000
        _ = store.append(seq: seq, text: text)
        setMain { [weak self] in
            self?.lastText = text
            self?.refreshCounts()
        }

        // ② 再尝试同步服务器（失败不影响本地）
        upload(seq: seq, text: text)
    }

    private func upload(seq: Int64, text: String) {
        guard let api else { return }
        Task {
            let body: [String: Any] = ["seq": seq, "text": text, "asr": "phone"]
            do {
                _ = try await api.post("/v1/rec/segment/text", json: body, as: UploadAck.self)
                await MainActor.run {
                    self.store.markUploaded(String(seq))
                    self.refreshCounts()
                }
            } catch {
                // 服务器不可达：保持未同步，下次 retryPending 再试
            }
        }
    }

    /// 补传未同步的文字（联网/进前台时调用）
    func retryPending() {
        guard let api, !syncing else { return }
        let todo = store.pending
        guard !todo.isEmpty else { return }
        syncing = true
        Task {
            for item in todo.prefix(50) {
                let body: [String: Any] = ["seq": item.seq, "text": item.text, "asr": "phone"]
                if (try? await api.post("/v1/rec/segment/text", json: body, as: UploadAck.self)) != nil {
                    await MainActor.run { self.store.markUploaded(item.id) }
                } else {
                    break   // 服务器还是不通，下次再来
                }
            }
            await MainActor.run {
                self.syncing = false
                self.refreshCounts()
            }
        }
    }

    private func refreshCounts() {
        let items = store.items
        todayCount = items.filter { Calendar.current.isDateInToday($0.at) }.count
        syncedCount = items.filter { $0.uploaded }.count
    }

    /// 供界面展示：今天的转写（最新在前）
    func todayItems() -> [TranscriptStore.Item] {
        store.items
            .filter { Calendar.current.isDateInToday($0.at) }
            .reversed()
    }
}

struct UploadAck: Decodable {
    let ok: Bool?
    let seq: Int64?
}
