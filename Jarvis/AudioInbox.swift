import Foundation

/// 把 BLE 收到的音频落到临时文件 → 手机 ASR → 文字回传服务器。
///
/// 设计要点：
/// - 音频只在手机本地短暂存在，转完即删（隐私）
/// - 回传只发文字（几十字节），服务器语义不变：/v1/rec/segment
/// - 手机不在/转写失败时，文件留在本地队列，下次重试
@MainActor
final class AudioInbox: ObservableObject {

    @Published var pending = 0
    @Published var lastText = ""

    private let asr = PhoneASR()
    private var queue: [URL] = []
    private var meta: [URL: (name: String, ts: Int64)] = [:]
    private var api: APIClient?

    func configure(api: APIClient) { self.api = api }

    func ingest(name: String, data: Data, wake: Bool, ts: Int64) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-ble", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        do {
            try data.write(to: url)
        } catch {
            return
        }
        meta[url] = (name: name, ts: ts)
        queue.append(url)
        pending = queue.count
        drain()
    }

    private func drain() {
        guard let url = queue.first else { return }
        asr.transcribe(fileURL: url) { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                self.finish(url: url, text: text)
            }
        }
    }

    private func finish(url: URL, text: String?) {
        queue.removeFirst()
        pending = queue.count
        defer {
            try? FileManager.default.removeItem(at: url)
            drain()
        }
        guard let text, !text.isEmpty, let api, let m = meta[url] else { return }
        lastText = text
        // 回传文字（服务器照旧归档/回顾）；seq 用时间戳秒
        Task {
            let body: [String: Any] = [
                "seq": m.ts / 1000,
                "text": text,
                "asr": "phone",
            ]
            _ = try? await api.post("/v1/rec/segment/text", json: body, as: UploadAck.self)
        }
    }
}

struct UploadAck: Decodable {
    let ok: Bool?
    let seq: Int64?
}
