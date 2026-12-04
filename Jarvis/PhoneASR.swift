import Foundation
import Speech
import AVFoundation

/// 手机端端侧 ASR（iOS 系统中文模型）
///
/// 2026-12-04 重写：原来直接把整段文件丢给 SFSpeechURLRecognitionRequest，
/// 结果 13:00 之后全部识别失败（text=nil 被静默丢弃），表现为"录音同步了但没转写"。
/// 原因：iOS 端侧识别对**单次时长**和**文件格式**都挑剔（ADTS .aac 常直接失败，>60 秒会报错）。
/// 现在统一：解码成 16k 单声道 WAV → 按 45 秒切片 → 逐片识别 → 拼接。
final class PhoneASR {

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let queue = DispatchQueue(label: "jarvis.asr.serial")
    private var busy = false

    static func requestAuth() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// 把一段 AAC/WAV 转成文字。失败返回 nil（调用方负责兜底上传）。
    func transcribe(fileURL: URL, completion: @escaping (String?) -> Void) {
        queue.async {
            while self.busy { Thread.sleep(forTimeInterval: 0.2) }
            self.busy = true
            let chunks = (try? Self.splitToWav(fileURL: fileURL, seconds: 45)) ?? []
            guard !chunks.isEmpty else {
                self.busy = false
                completion(nil)
                return
            }
            var parts: [String] = []
            var idx = 0
            func next() {
                guard idx < chunks.count else {
                    self.busy = false
                    let text = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    completion(text.isEmpty ? nil : text)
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

    /// 用 AVAudioFile 读（原生支持 AAC/ADTS/WAV），转 16k 单声道 PCM WAV，按秒切块
    static func splitToWav(fileURL: URL, seconds: Double) throws -> [URL] {
        let inFile = try AVAudioFile(forReading: fileURL)
        let inFormat = inFile.processingFormat
        let totalFrames = AVAudioFrameCount(inFile.length)
        guard totalFrames > 0 else { return [] }

        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: 16000,
                                            channels: 1,
                                            interleaved: true) else { return [] }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return [] }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-asr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let framesPerChunk = AVAudioFrameCount(Double(16000) * seconds)
        var urls: [URL] = []
        var chunkIndex = 0

        // 一次性读入（单段最长 5 分钟，16k 单声道约 9.6MB，可接受）
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: totalFrames) else { return [] }
        try inFile.read(into: inBuf)

        // 转成目标格式
        let ratio = 16000.0 / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(totalFrames) * ratio) + 4096
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { return [] }
        var supplied = false
        var convError: NSError?
        let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuf
        }
        guard status != .error, outBuf.frameLength > 0 else { return [] }

        // 按块写 WAV
        var offset: AVAudioFrameCount = 0
        while offset < outBuf.frameLength {
            let remain = outBuf.frameLength - offset
            let take = min(framesPerChunk, remain)
            guard let slice = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: take) else { break }
            slice.frameLength = take
            if let dst = slice.int16ChannelData?[0], let src = outBuf.int16ChannelData?[0] {
                memcpy(dst, src + Int(offset), Int(take) * MemoryLayout<Int16>.size)
            }
            let url = dir.appendingPathComponent("chunk_\(chunkIndex)_\(Int(Date().timeIntervalSince1970)).wav")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            if let outFile = try? AVAudioFile(forWriting: url, settings: settings) {
                try? outFile.write(from: slice)
                urls.append(url)
                chunkIndex += 1
            }
            offset += take
        }
        return urls
    }
}
