import Foundation
import AVFoundation
import SherpaOnnx
import os

/// SenseVoiceSmall 的完整输出：文本 + 语种 + 情感 + 声音事件（原始标签全部保留）
struct SenseVoiceResult {
    let text: String
    let lang: String        // zh / en / yue / ja / ko
    let emotion: String     // NEUTRAL / HAPPY / SAD / ANGRY
    let events: [String]    // Laughter / Cough / Sigh ...
    let raw: String         // 模型原始返回（含所有 <|...|> 标签）
}

/// 端侧多语种 ASR：sherpa-onnx + SenseVoiceSmall(int8)
/// 中文准确率优于系统识别，且自带语种/情感/事件标签，后续统计要用。
final class SenseVoiceASR {
    static let shared = SenseVoiceASR()

    private let log = Logger(subsystem: "com.jarvis.asr", category: "sensevoice")
    private var recognizer: SherpaOnnxOfflineRecognizer?
    private var failed = false
    private let lock = NSLock()

    @discardableResult
    func prepare() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if recognizer != nil { return true }
        if failed { return false }
        guard let onnx = Bundle.main.urls(forResourcesWithExtension: "onnx", subdirectory: nil)?.first,
              let tokens = Bundle.main.url(forResource: "tokens", withExtension: "txt") else {
            log.notice("sensevoice model not bundled")
            failed = true
            return false
        }
        let sv = sherpaOnnxOfflineSenseVoiceModelConfig(model: onnx.path, language: "auto",
                                                        useInverseTextNormalization: true)
        var mc = sherpaOnnxOfflineModelConfig(tokens: tokens.path, numThreads: 2, senseVoice: sv)
        mc.debug = 0
        var cfg = sherpaOnnxOfflineRecognizerConfig(featConfig: sherpaOnnxFeatureConfig(), modelConfig: mc)
        recognizer = SherpaOnnxOfflineRecognizer(config: &cfg)
        log.notice("sensevoice ready: \(onnx.lastPathComponent, privacy: .public)")
        return true
    }

    func transcribe(fileURL: URL) -> SenseVoiceResult? {
        guard prepare(), let rec = recognizer else { return nil }
        guard let samples = Self.loadSamples(url: fileURL) else { return nil }
        let step = 16_000 * 60
        var raws: [String] = []
        var i = 0
        while i < samples.count {
            let end = min(i + step, samples.count)
            let r = rec.decode(samples: Array(samples[i..<end]), sampleRate: 16000)
            let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { raws.append(t) }
            i = end
        }
        let raw = raws.joined()
        guard !raw.isEmpty else { return nil }
        let parsed = Self.parse(raw)
        log.notice("sensevoice done lang=\(parsed.lang, privacy: .public) emo=\(parsed.emotion, privacy: .public) chars=\(parsed.text.count)")
        return parsed
    }

    /// 解析 SenseVoice 标签：<|zh|><|HAPPY|><|Speech|><|woitn|>正文<|Laughter|>
    static func parse(_ raw: String) -> SenseVoiceResult {
        var lang = "", emotion = ""
        var events: [String] = []
        var text = raw
        let pattern = try! NSRegularExpression(pattern: "<\\|([^|]+)\\|>")
        let ns = raw as NSString
        let matches = pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            guard m.numberOfRanges > 1 else { continue }
            let tag = ns.substring(with: m.range(at: 1))
            switch tag.lowercased() {
            case "zh", "en", "yue", "ja", "ko": lang = tag.lowercased()
            case "neutral", "happy", "sad", "angry": emotion = tag.uppercased()
            case "speech", "bgm", "woitn", "itn", "withitn", "withoutitn": break
            default: events.append(tag)
            }
            text = text.replacingOccurrences(of: "<|\(tag)|>", with: "")
        }
        text = text.replacingOccurrences(of: "<|", with: "")
            .replacingOccurrences(of: "|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SenseVoiceResult(text: text, lang: lang, emotion: emotion, events: events, raw: raw)
    }

    static func loadSamples(url: URL) -> [Float]? {
        var src = url
        if (try? AVAudioFile(forReading: url)) == nil {
            if let m4a = try? PhoneASR.exportToM4A(url) { src = m4a }
        }
        guard let file = try? AVAudioFile(forReading: src),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return nil }
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        try? file.read(into: inBuf)
        let cap = AVAudioFrameCount(Double(frames) * 16000 / file.processingFormat.sampleRate) + 4096
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return nil }
        var supplied = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return inBuf
        }
        if err != nil || outBuf.frameLength == 0 { return nil }
        guard let ch = outBuf.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
    }
}
