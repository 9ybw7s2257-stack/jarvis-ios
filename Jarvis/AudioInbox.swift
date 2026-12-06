import Foundation
import AVFoundation
import Combine

/// BLE 音频 → 本地 ASR → **拼成句子** → 本地保存 → 有网时同步
///
/// 为什么不在 ASR 回调里直接存：手表每 30 秒（或静音 0.8s）切一段，
/// 一段可能只是半句话。用户看到"按秒截断"的碎片，读起来不成句。
/// 所以这里做**句子组装**：碎片先攒进 buffer，遇到句末标点或停顿 6 秒才落一条。
/// 并发标注：跨线程只读写自己的队列/存储，不共享 UI 状态，故显式声明 @unchecked Sendable
/// 小工具：在并发闭包里安全地累计计数（Swift 6 不再允许捕获可变 var）
private final class MutBox<T>: @unchecked Sendable {
    var v: T
    init(_ x: T) { v = x }
}

final class AudioInbox: ObservableObject, @unchecked Sendable {

    @Published var pending = 0
    @Published var todayCount = 0
    @Published var syncedCount = 0
    @Published var lastText = ""
    /// 补传进度文案（"补传中 2/5 段"），DevicesView / 设置页展示
    @Published var uploadNote = ""
    /// 最近一次上传失败原因（没有就空）
    @Published var lastUploadError = ""
    /// 最近一次成功转写/上传时间（手表页"已同步到"）
    @Published var lastSyncedAt: Date? = nil
    /// 本地有音频但没转写记录的段数
    @Published var untranscribed = 0
    /// 补转进度文案
    @Published var retranscribeNote = ""

    private let retriedKey = "jarvis.retried.audio"
    private var retranscribing = false

    let store = TranscriptStore()
    // 用户可改：0=不保留；默认 7 天（2026-12-04 用户要看/听原始录音）
    var keepAudioDays: Int = UserDefaults.standard.object(forKey: "keep_audio_days") as? Int ?? 7

    private let asr = PhoneASR()
    private var queue: [URL] = []
    private var meta: [URL: (name: String, ts: Int64)] = [:]
    private var api: APIClient?
    private var syncing = false
    private var processing = false
    private var uploadTimer: Timer?

    // 句子组装
    private var buffer = ""
    /// SenseVoice 的语种/情感/事件，按句子 seq 暂存，随文字一起上传
    private var pendingMeta: SenseVoiceResult?
    private var metaBySeq: [Int64: SenseVoiceResult] = [:]
    private var bufferStarted: Date?
    private var flushWork: DispatchWorkItem?

    private let sentenceEnds: [Character] = ["。", "！", "？", "!", "?", "…", "\n", "；", ";"]

    func configure(api: APIClient) {
        self.api = api
        retryPending()
        scanUntranscribed()
        // 每 60 秒检查一次：有积压就自动补传，不再需要手动触发
        uploadTimer?.invalidate()
        uploadTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.store.pending.isEmpty == false && !self.syncing {
                self.uploadNote = "待传 \(self.store.pending.count) 段，正在补传…"
                self.retryPending()
            } else if self.store.pending.isEmpty {
                self.uploadNote = ""
            }
        }
    }

    private func setMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: - 音频入口

    func ingest(name: String, data: Data, wake: Bool, ts: Int64) {
        NSLog("[jarvis] ingest recv %@ bytes=%d", name, data.count)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-ble", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        guard (try? data.write(to: url)) != nil else { return }
        meta[url] = (name: name, ts: ts)
        queue.append(url)
        if pending != queue.count { pending = queue.count }
        drain()
    }

    private func drain() {
        // 只允许一个文件在转写；回调可能来自任意线程，统一回主线程推进队列
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.processing, let url = self.queue.first else { return }
            self.processing = true
            // 45 秒还没回调（模型卡住/文件坏）就强制跳过，避免整个队列停死
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                guard let self, self.processing else { return }
                NSLog("[jarvis] asr watchdog skip %@", url.lastPathComponent)
                self.finish(url: url, text: nil, meta: nil)
            }
            self.asr.transcribe(fileURL: url) { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .text(let r): self.finish(url: url, text: r.text, meta: r)
                case .empty:       self.finish(url: url, text: nil, meta: nil)
                case .undecodable: self.finish(url: url, text: nil, meta: nil)
                }
            }
        }
    }

    private func finish(url: URL, text: String?, meta: SenseVoiceResult?) {
        DispatchQueue.main.async { [weak self] in
            self?.finishOnMain(url: url, text: text, asrMeta: meta)
        }
    }

    private func finishOnMain(url: URL, text: String?, asrMeta: SenseVoiceResult?) {
        guard processing else { return }   // 防 watchdog 与正常回调重复收尾
        if queue.isEmpty == false { queue.removeFirst() }
        processing = false
        if pending != queue.count { pending = queue.count }

        defer {
            // 音频保留策略：keepAudioDays > 0 才留下（放 Documents/audio），否则删
            if keepAudioDays > 0 {
                keepAudio(url: url)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
            drain()
        }
        guard let text, !text.isEmpty else { return }

        // 语音提问：手表唤醒后录的这段不当录音归档，走问答并把答复回给手表
        let tsAsk = meta[url]?.ts ?? 0
        if BleAudioCentral.shared.pendingVoiceTs == tsAsk {
            BleAudioCentral.shared.pendingVoiceTs = 0
            // 问句先做一次服务器 ASR 复核：端侧 SenseVoice 容易把「现在几点」
            // 听成「一线模式」之类。复核失败（出门没服务器）就回退端侧文字。
            if looksSuspicious(text, fileURL: url) {
                Task {
                    let better = await serverRecheck(url: url, ts: tsAsk)
                    await MainActor.run {
                        self.askWatch(question: (better?.isEmpty == false ? better! : text))
                    }
                }
            } else {
                askWatch(question: text)
            }
            return
        }

        lastSyncedAt = Date()
        appendFragment(text, meta: asrMeta)

        // B 方案：端侧结果可疑 → 服务器复核，取更完整的那份
        let ts = meta[url]?.ts ?? Int64(Date().timeIntervalSince1970 * 1000)
        uploadAudioToServer(url: url, ts: ts)
        if looksSuspicious(text, fileURL: url) {
            Task {
                if let better = await serverRecheck(url: url, ts: ts), better.count > text.count {
                    await MainActor.run {
                        if let item = self.store.items.last(where: { $0.seq == ts }) {
                            self.store.updateText(item.id, text: better)
                            self.uploadNote = "端侧结果可疑，已用服务器版本"
                        }
                    }
                }
            }
        }
    }

    /// 手表语音问答：把问题发给服务器，答复通过 BLE 回给手表播报
    private func askWatch(question: String) {
        var q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        // ASR 可能把唤醒词前面的一整段话都转进来：只取最后一个唤醒词之后的部分。
        for wake in ["你好小贾", "你好，小贾", "小贾", "贾维斯"] {
            if let r = q.range(of: wake, options: .backwards) {
                q = String(q[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        // 手机端本地回答：出门没有服务器时也能回应最常用的唤醒/时间/待办。
        // 这些答案不依赖 /v1/chat，蓝牙一通就能回给手表。
        if q.isEmpty || (q.count <= 8 && (q.contains("你好") || q.contains("小贾") || q.contains("贾维斯"))) {
            BleAudioCentral.shared.sendSay("我在")
            return
        }
        if q.contains("待办") || q.contains("要办") {
            let n = store.items.filter { Calendar.current.isDateInToday($0.at) }.count
            BleAudioCentral.shared.sendSay(n > 0 ? "今天记了 \(n) 句，待办等联网后整理" : "今天还没有记录")
            return
        }
        if q.contains("几点") || q.contains("时间") {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            BleAudioCentral.shared.sendSay("现在 " + f.string(from: Date()))
            return
        }
        guard let api else { return }
        Task {
            do {
                let r = try await api.post("/v1/chat", json: ["text": q, "kind": "ask"], as: VoiceAskReply.self)
                let answer = (r.reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                BleAudioCentral.shared.sendSay(answer.isEmpty ? "我没听清" : String(answer.prefix(80)))
            } catch {
                BleAudioCentral.shared.sendSay("网络不太好")
            }
        }
    }

    /// 取服务器上的音频播放地址（专业版开启"音频存服务器"后才有）
    func serverAudioURL(seq: Int64, date: Date) async -> URL? {
        guard let api else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: date)
        guard let resp = try? await api.get("/v1/rec/audio/url?seq=\(seq)&day=\(day)", as: AudioURLResp.self),
              let path = resp.url, resp.ok == true else { return nil }
        return URL(string: api.server + path)
    }

    /// 把原始音频存到服务器（仅专业版；设置里开启后调用）
    func uploadAudioToServer(url: URL, ts: Int64) {
        guard let api, UserDefaults.standard.bool(forKey: "upload_audio_server") else { return }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let at = Date(timeIntervalSince1970: Double(ts) / 1000)
        Task {
            _ = try? await api.postMultipart("/v1/rec/audio/save", fileURL: url,
                                             fields: ["seq": "\(ts)", "started_at": iso.string(from: at)])
        }
    }

    /// 找某句话对应的原始录音（文件名 seg_<毫秒>.aac，按时间就近匹配 ±90 秒）
    func audioURL(near date: Date) -> URL? {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audio", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        let target = date.timeIntervalSince1970 * 1000
        var best: (URL, Double)?
        for f in files where f.pathExtension.lowercased() == "aac" || f.pathExtension.lowercased() == "wav" {
            let base = f.deletingPathExtension().lastPathComponent
            guard let ms = Double(base.replacingOccurrences(of: "seg_", with: "")) else { continue }
            let d = abs(ms - target) / 1000.0
            if d <= 90, best == nil || d < best!.1 {
                best = (f, d)
            }
        }
        return best?.0
    }

    private func keepAudio(url: URL) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.moveItem(at: url, to: dest)
        pruneAudio(maxDays: keepAudioDays)
    }

    private func pruneAudio(maxDays: Int) {
        guard maxDays > 0 else { return }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audio", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-Double(maxDays) * 86400)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for f in files {
            if let d = try? f.resourceValues(forKeys: [.creationDateKey]).creationDate, d < cutoff {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: - 句子组装

    /// 收到一段识别结果：并入 buffer，成句就落库
    private func appendFragment(_ fragment: String, meta: SenseVoiceResult? = nil) {
        if let meta { pendingMeta = meta }
        let f = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty else { return }
        if buffer.isEmpty { bufferStarted = Date() }
        buffer += f

        // 有句末标点 → 立刻成句
        if let last = buffer.last, sentenceEnds.contains(last) {
            flushBuffer()
            return
        }
        // 没有标点：攒到 60 字也强制成句，避免一直不落
        if buffer.count >= 60 {
            buffer += "。"
            flushBuffer()
            return
        }
        // 否则等 6 秒没新内容再落（Dart 静默 6s 视为一句结束）
        flushWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flushBuffer() }
        flushWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: w)
    }

    private func flushBuffer() {
        flushWork?.cancel()
        flushWork = nil
        var text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "，,、 "))
        buffer = ""
        guard !text.isEmpty else { return }
        let at = bufferStarted ?? Date()
        bufferStarted = nil
        guard let item = store.append(text: text, at: at) else { return }
        if let m = pendingMeta {
            metaBySeq[item.seq] = m
            pendingMeta = nil
        }
        setMain { [weak self] in
            self?.lastText = text
            self?.refreshCounts()
        }
        upload(item: item)
    }

    // MARK: - 同步服务器

    private func upload(item: TranscriptStore.Item) {
        guard let api else { return }
        Task {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            // 关键：补转的历史句子必须带原始时间，否则服务器按"现在"入库，
            // 回顾页按天查永远看不到这些历史内容（2026-12-05 实测）
            var body: [String: Any] = ["seq": item.seq, "text": item.text,
                                       "asr": "phone", "started_at": iso.string(from: item.at)]
            if let m = metaBySeq[item.seq] {
                body["lang"] = m.lang
                body["emotion"] = m.emotion
                body["events"] = m.events.joined(separator: ",")
                body["raw"] = m.raw
            }
            do {
                _ = try await api.post("/v1/rec/segment/text", json: body, as: UploadAck.self)
                await MainActor.run {
                    self.store.markUploaded(item.id)
                    self.refreshCounts()
                    if self.pending > 0 {
                        self.uploadNote = "补传中… 还剩 \(self.pending) 段"
                    }
                }
            } catch {
                await MainActor.run {
                    self.lastUploadError = error.localizedDescription
                    self.uploadNote = "补传失败，20 秒后重试（剩 \(self.pending) 段）"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                    self?.retryPending()
                }
            }
        }
    }

    /// 从服务器补拉历史（换手机 / BLE 没传成功 / 重装 App 都能恢复）
    /// 拉最近 N 天，按 seq 去重后写入本地库（标记已上传，不再回传）
    func backfill(days: Int = 7) async {
        guard let api else { return }
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = .current

        // 用类内计数器 + 串行队列避免 Swift 6 并发捕获报错
        let added = MutBox(0)
        for offset in 0..<days {
            guard let d = cal.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let day = fmt.string(from: d)
            guard let resp = try? await api.get("/v1/rec/segments?day=\(day)&limit=500", as: SegmentsResponse.self) else { continue }
            for seg in (resp.segments ?? []) {
                guard let seq = seg.seq, let text = seg.text, !text.isEmpty else { continue }
                if store.contains(seq: seq) { continue }
                let at = Self.parseISO(seg.startedAt) ?? d
                if store.append(text: text, at: at, seq: seq) != nil {
                    added.v += 1
                }
            }
        }
        await MainActor.run {
            self.refreshCounts()
            self.lastText = added.v > 0 ? "已从服务器补拉 \(added.v) 句" : self.lastText
        }
    }

    static func parseISO(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// 端侧识别结果是否可疑（字/秒过低、或出现连续重复片段）
    private func looksSuspicious(_ text: String, fileURL: URL) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 4 { return true }
        // 长度/时长比：正常中文口语 ≥ 2.5 字/秒；< 1.2 基本是漏识别
        let asset = AVURLAsset(url: fileURL)
        let secs = CMTimeGetSeconds(asset.duration)
        if secs.isFinite, secs > 1 {
            let ratio = Double(t.count) / secs
            if ratio < 1.2 { return true }
        }
        // 连续重复：同一 2 字片段出现 ≥3 次（"把车把车把车…"）
        var seen: [String: Int] = [:]
        let chars = Array(t)
        if chars.count >= 6 {
            for i in 0..<(chars.count - 1) {
                let g = String(chars[i...i+1])
                seen[g, default: 0] += 1
                if seen[g, default: 0] >= 4 { return true }
            }
        }
        return false
    }

    /// 可疑结果交服务器复核；返回服务器文本（失败返回 nil）
    private func serverRecheck(url: URL, ts: Int64) async -> String? {
        guard let api else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let at = Date(timeIntervalSince1970: Double(ts) / 1000)
        guard let data = try? await api.postMultipart("/v1/rec/segment", fileURL: url,
                                                      fields: ["seq": "\(ts)", "started_at": iso.string(from: at)]),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = obj["text"] as? String, !text.isEmpty else { return nil }
        return text
    }

    /// 端侧 ASR 失败兜底：音频交服务器 ASR
    private func uploadAudioFallback(url: URL) {
        guard let api else { return }
        let ts = meta[url]?.ts ?? Int64(Date().timeIntervalSince1970 * 1000)
        Task {
            do {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime]
                let at = Date(timeIntervalSince1970: Double(ts) / 1000)
                _ = try await api.postMultipart("/v1/rec/segment", fileURL: url,
                                                fields: ["seq": "\(ts)", "started_at": iso.string(from: at)])
                await MainActor.run {
                    self.markAttempted(ts)
                    self.lastSyncedAt = Date()
                    self.lastUploadError = ""
                    self.uploadNote = "端侧识别失败，已交服务器转写"
                    self.refreshCounts()
                    self.scanUntranscribed()
                }
            } catch {
                NSLog("[jarvis] uploadAudioFallback failed: %@", String(describing: error))
                await MainActor.run {
                    self.lastUploadError = "音频兜底上传失败：" + error.localizedDescription
                    self.uploadNote = "识别失败 + 上传失败，20 秒后重试"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                    self?.uploadAudioFallback(url: url)
                }
            }
        }
    }

    func retryPending() {
        guard let api, !syncing else { return }
        let todo = store.pending
        guard !todo.isEmpty else { return }
        syncing = true
        Task {
            let failed = MutBox(false)
            let firstError = MutBox("")
            for (idx, item) in todo.prefix(200).enumerated() {
                await MainActor.run {
                    self.uploadNote = "补传中 \(idx + 1)/\(todo.count) 段…"
                }
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime]
                let body: [String: Any] = ["seq": item.seq, "text": item.text,
                                           "asr": "phone", "started_at": iso.string(from: item.at)]
                do {
                    _ = try await api.post("/v1/rec/segment/text", json: body, as: UploadAck.self)
                    await MainActor.run { self.store.markUploaded(item.id) }
                } catch {
                    // 单条失败不打断整批：继续下一条，最后统一安排重试
                    failed.v = true
                    if firstError.v.isEmpty { firstError.v = error.localizedDescription }
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            await MainActor.run {
                self.syncing = false
                self.refreshCounts()
                if failed.v {
                    self.lastUploadError = firstError.v.isEmpty ? "部分文字同步失败" : firstError.v
                    self.uploadNote = "部分未传成功，30 秒后重试（剩 \(self.pending) 段）"
                }
            }
            if failed.v {
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    self?.retryPending()
                }
            } else if failed.v == false {
                // 还有积压就继续下一批（原来 prefix(50) 传完就停，永远卡在 50）
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    if self.store.pending.isEmpty == false { self.retryPending() }
                }
            }
        }
    }

    /// 扫描本地音频目录，找出「文件名里的 seq 在转写库里不存在」的段
    func scanUntranscribed() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audio", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            untranscribed = 0
            return
        }
        let known = Set(store.items.map { $0.seq })
        let attempted = Set(((UserDefaults.standard.array(forKey: retriedKey) as? [String]) ?? []).compactMap { Int64($0) })
        var missing = 0
        for f in files {
            guard let seq = Self.seq(from: f.lastPathComponent) else { continue }
            if !known.contains(seq) && !attempted.contains(seq) { missing += 1 }
        }
        untranscribed = missing
    }

    /// 记住这段已处理过（补转成功或已交服务器），避免"未转写"计数永远不降
    private func markAttempted(_ seq: Int64) {
        var arr = (UserDefaults.standard.array(forKey: retriedKey) as? [String]) ?? []
        let key = String(seq)
        if !arr.contains(key) {
            arr.append(key)
            if arr.count > 8000 { arr.removeFirst(arr.count - 8000) }
            UserDefaults.standard.set(arr, forKey: retriedKey)
        }
    }

    static func seq(from name: String) -> Int64? {
        // seg_1796366430892.aac → 1796366430892
        guard let r = name.range(of: "seg_") else { return nil }
        let rest = name[r.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return Int64(digits)
    }

    /// 补转历史音频：逐段跑端侧 ASR，成功就入库并上传服务器
    func retranscribeHistory(limit: Int = 100) {
        guard !retranscribing else { return }
        retranscribing = true
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audio", isDirectory: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let known = Set(store.items.map { $0.seq })
        let attempted = Set(((UserDefaults.standard.array(forKey: retriedKey) as? [String]) ?? []).compactMap { Int64($0) })
        var todo: [URL] = []
        for f in files {
            guard let seq = Self.seq(from: f.lastPathComponent) else { continue }
            if known.contains(seq) || attempted.contains(seq) { continue }
            todo.append(f)
            if todo.count >= limit { break }
        }
        guard !todo.isEmpty else {
            retranscribing = false
            untranscribed = 0
            retranscribeNote = ""
            return
        }
        var done = 0
        func next() {
            guard done < todo.count else {
                retranscribing = false
                retranscribeNote = ""
                scanUntranscribed()
                refreshCounts()
                return
            }
            let url = todo[done]
            done += 1
            if done % 5 == 1 {
                DispatchQueue.main.async { self.retranscribeNote = "补转历史 \(done)/\(todo.count)…" }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.asr.transcribe(fileURL: url) { [weak self] outcome in
                guard let self else { return }
                if case .undecodable = outcome {
                    let seq = Self.seq(from: url.lastPathComponent) ?? 0
                    self.markAttempted(seq)          // 坏文件：标记后不再重试、不上传
                    next()
                    return
                }
                let text: String? = { if case .text(let r) = outcome { return r.text }; return nil }()
                if let text, !text.isEmpty {
                    let seq = Self.seq(from: url.lastPathComponent) ?? 0
                    let at = Date(timeIntervalSince1970: Double(seq) / 1000)
                    if let item = self.store.append(text: text, at: at) {
                        self.markAttempted(seq)
                        self.upload(item: item)
                    }
                } else {
                    // 历史补转：解码成功但没人声 → 标记跳过，别把静音传到服务器刷幻觉
                    let seq = Self.seq(from: url.lastPathComponent) ?? 0
                    self.markAttempted(seq)
                }
                next()
            }
            }
        }
        next()
    }

    /// 把当前所有未同步文字标记为已处理：本地文字保留，只是不再重试上传。
    /// 用于服务器同步长期失败、但用户不需要服务端副本的情况。
    func clearPending() {
        for item in store.pending {
            store.markUploaded(item.id)
        }
        refreshCounts()
        uploadNote = ""
        lastUploadError = ""
    }

    func refreshCounts() {
        let items = store.items
        todayCount = items.filter { Calendar.current.isDateInToday($0.at) }.count
        syncedCount = items.filter { $0.uploaded }.count
        pending = items.filter { !$0.uploaded }.count
        if pending == 0 {
            uploadNote = ""
            lastUploadError = ""
        }
    }

    /// 按天取本地副本（回顾页离线回退用）
    func items(onDay day: String) -> [TranscriptStore.Item] {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return store.items.filter { f.string(from: $0.at) == day }.sorted { $0.at < $1.at }
    }

    func todayItems() -> [TranscriptStore.Item] {
        store.items.filter { Calendar.current.isDateInToday($0.at) }
    }

    func hourlyToday() -> [(hour: Int, items: [TranscriptStore.Item])] {
        store.byHour(todayItems())
    }
}

struct UploadAck: Decodable {
    let ok: Bool?
    let seq: Int64?
}

struct VoiceAskReply: Decodable {
    let reply: String?
}

struct AudioURLResp: Decodable {
    let ok: Bool?
    let url: String?
}
