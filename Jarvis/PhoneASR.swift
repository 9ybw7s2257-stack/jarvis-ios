import Foundation
import Speech
import AVFoundation
import os

/// 手机端端侧 ASR（iOS 系统中文模型）
///
/// 2026-12-04 重写：原来直接把整段文件丢给 SFSpeechURLRecognitionRequest，
/// 结果 13:00 之后全部识别失败（text=nil 被静默丢弃），表现为"录音同步了但没转写"。
/// 原因：iOS 端侧识别对**单次时长**和**文件格式**都挑剔（ADTS .aac 常直接失败，>60 秒会报错）。
/// 现在统一：解码成 16k 单声道 WAV → 按 45 秒切片 → 逐片识别 → 拼接。
final class PhoneASR {

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let log = Logger(subsystem: "com.jarvis.asr", category: "phone")
    private let queue = DispatchQueue(label: "jarvis.asr.serial")
    private var busy = false

    static func requestAuth() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    enum Outcome {
        case text(SenseVoiceResult)      // 识别出文字
        case empty             // 音频能解码，但没人声
        case undecodable       // 音频本身坏了/格式不支持
    }

    /// 把一段 AAC/WAV 转成文字；用 Outcome 区分「没声音」和「文件坏了」。
    func transcribe(fileURL: URL, completion: @escaping (Outcome) -> Void) {
        queue.async {
            while self.busy { Thread.sleep(forTimeInterval: 0.2) }
            self.busy = true
            if SenseVoiceASR.shared.prepare() {
                let r = SenseVoiceASR.shared.transcribe(fileURL: fileURL)
                self.busy = false
                if let r, !r.text.isEmpty { completion(.text(r)) } else { completion(.empty) }
                return
            }
            var chunks = (try? Self.splitToWav(fileURL: fileURL, seconds: 45)) ?? []
            // AVAudioFile 读不了裸 ADTS(.aac) 时会返回 0 块；先用系统导出成 m4a 再解码，
            // 否则这些录音会被当成"坏文件"直接跳过（实测下午很多段就是这样丢的）
            if chunks.isEmpty {
                if let m4a = try? Self.exportToM4A(fileURL) {
                    chunks = (try? Self.splitToWav(fileURL: m4a, seconds: 45)) ?? []
                    try? FileManager.default.removeItem(at: m4a)
                }
            }
            self.log.notice("ASR start \(fileURL.lastPathComponent, privacy: .public) chunks=\(chunks.count)")
            guard !chunks.isEmpty else {
                self.busy = false
                self.log.notice("ASR undecodable \(fileURL.lastPathComponent, privacy: .public)")
                completion(.undecodable)
                return
            }
            var parts: [String] = []
            var idx = 0
            func next() {
                guard idx < chunks.count else {
                    self.busy = false
                    let text = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    self.log.notice("ASR done \(fileURL.lastPathComponent, privacy: .public) chars=\(text.count)")
                    completion(text.isEmpty ? .empty : .text(SenseVoiceResult(text: text, lang: "", emotion: "", events: [], raw: text)))
                    return
                }
                let c = chunks[idx]
                idx += 1
                self.recognize(file: c) { t in
                    if let t, !t.isEmpty { parts.append(t) }
                    try? FileManager.default.removeItem(at: c)
                    next()
                }
            }
            next()
        }
    }

    private func recognize(file: URL, completion: @escaping (String?) -> Void) {
        guard let recognizer, recognizer.isAvailable else { completion(nil); return }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        var done = false
        // 20 秒没结果就放弃（系统识别偶尔会卡住不回调，卡住会让整条补转队列停死）
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            if done { return }
            done = true
            self.log.notice("ASR timeout \(file.lastPathComponent, privacy: .public)")
            completion(nil)
        }
        recognizer.recognitionTask(with: request) { result, error in
            if done { return }
            if let result, result.isFinal {
                done = true
                completion(result.bestTranscription.formattedString)
            } else if error != nil {
                done = true
                completion(nil)
            }
        }
    }

    // MARK: - 解码 + 切片

    /// 用 AVAudioFile 读（原生支持 AAC/ADTS/WAV），转 16k 单声道，按 45 秒切片。
    ///
    /// 2026-12-04 修崩溃：上一版手工 memcpy 到 int16 交错缓冲再写 WAV，
    /// AVAudioFile 期望的是它自己的 processingFormat（float32 非交错），
    /// 格式不匹配直接触发 AudioToolbox 的 CAVerboseAbort → SIGTRAP（点补转秒退）。
    /// 现在全部按 file.processingFormat 写，不再手工构造 PCM。
    /// 把系统解不开的音频（裸 ADTS）交给 AVAssetExportSession 转成 m4a
    static func exportToM4A(_ url: URL) throws -> URL {
        let asset = AVURLAsset(url: url)
        guard asset.tracks(withMediaType: .audio).isEmpty == false else {
            throw NSError(domain: "jarvis.asr", code: 1, userInfo: nil)
        }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("conv_\(UUID().uuidString).m4a")
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "jarvis.asr", code: 2, userInfo: nil)
        }
        session.outputURL = out
        session.outputFileType = .m4a
        let sem = DispatchSemaphore(value: 0)
        session.exportAsynchronously { sem.signal() }
        _ = sem.wait(timeout: .now() + 30)
        guard session.status == .completed else {
            throw NSError(domain: "jarvis.asr", code: 3, userInfo: nil)
        }
        return out
    }

    static func splitToWav(fileURL: URL, seconds: Double) throws -> [URL] {
        let inFile = try AVAudioFile(forReading: fileURL)
        let inFormat = inFile.processingFormat
        let totalFrames = inFile.length
        guard totalFrames > 0 else { return [] }

        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                        sampleRate: 16000,
                                        channels: 1,
                                        interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: target) else { return [] }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-asr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]

        var urls: [URL] = []
        var outFile: AVAudioFile?
        var framesInFile: AVAudioFramePosition = 0
        let framesPerChunk = AVAudioFramePosition(16000 * seconds)

        while inFile.framePosition < totalFrames {
            let remain = AVAudioFrameCount(min(Double(totalFrames - inFile.framePosition),
                                               Double(inFormat.sampleRate * 2)))
            guard remain > 0,
                  let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: remain) else { break }
            try inFile.read(into: inBuf, frameCount: remain)
            if inBuf.frameLength == 0 { break }

            let outCap = AVAudioFrameCount(Double(inBuf.frameLength) * 16000 / inFormat.sampleRate) + 1024
            guard let conv = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCap) else { break }
            var supplied = false
            var convError: NSError?
            converter.convert(to: conv, error: &convError) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return inBuf
            }
            if let e = convError { throw e }
            guard conv.frameLength > 0 else { continue }

            var offset: AVAudioFrameCount = 0
            while offset < conv.frameLength {
                if outFile == nil || framesInFile >= framesPerChunk {
                    let url = dir.appendingPathComponent("chunk_\(urls.count)_\(Int(Date().timeIntervalSince1970)).wav")
                    outFile = try AVAudioFile(forWriting: url, settings: outSettings)
                    urls.append(url)
                    framesInFile = 0
                }
                guard let f = outFile else { break }
                let writeFormat = f.processingFormat
                let take = min(conv.frameLength - offset, AVAudioFrameCount(max(0, framesPerChunk - framesInFile)))
                guard take > 0, let slice = AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: take) else { break }
                slice.frameLength = take
                let chCount = Int(min(writeFormat.channelCount, target.channelCount))
                for ch in 0..<chCount {
                    if let src = conv.floatChannelData?[ch], let dst = slice.floatChannelData?[ch] {
                        memcpy(dst, src.advanced(by: Int(offset)), Int(take) * MemoryLayout<Float>.size)
                    }
                }
                try f.write(from: slice)
                framesInFile += AVAudioFramePosition(take)
                offset += take
            }
        }
        return urls
    }
}
