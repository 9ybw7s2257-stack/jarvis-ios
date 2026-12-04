import Foundation
import AVFoundation
import SherpaOnnx
import os

/// 端侧中文 ASR：sherpa-onnx + paraformer-zh（阿里 FunASR 模型）
final class ParaformerASR {
    static let shared = ParaformerASR()

    private let log = Logger(subsystem: "com.jarvis.asr", category: "paraformer")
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
            log.notice("paraformer model not bundled")
            failed = true
            return false
        }
        var pf = sherpaOnnxOfflineParaformerModelConfig()
        pf.model = onnx.path
        var mc = sherpaOnnxOfflineModelConfig(tokens: tokens.path, paraformer: pf, numThreads: 2)
        mc.debug = 0
        var cfg = sherpaOnnxOfflineRecognizerConfig(featConfig: sherpaOnnxFeatureConfig(), modelConfig: mc)
        recognizer = SherpaOnnxOfflineRecognizer(config: &cfg)
        log.notice("paraformer ready: \(onnx.lastPathComponent, privacy: .public)")
        return true
    }

    func transcribe(fileURL: URL) -> String? {
        guard prepare(), let rec = recognizer else { return nil }
        guard let samples = Self.loadSamples(url: fileURL) else { return nil }
        let step = 16_000 * 60
        var parts: [String] = []
        var i = 0
        while i < samples.count {
            let end = min(i + step, samples.count)
            let r = rec.decode(samples: Array(samples[i..<end]), sampleRate: 16000)
            let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
            i = end
        }
        let text = parts.joined()
        log.notice("paraformer done \(fileURL.lastPathComponent, privacy: .public) chars=\(text.count)")
        return text.isEmpty ? nil : text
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
