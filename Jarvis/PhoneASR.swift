import Foundation
import Speech

/// 手机端离线 ASR（iOS 自带中文端侧模型）
///
/// 为什么放手机：手表那颗 25MB 的 CTC 小模型对长句基本转不出（实测 CER 39%），
/// 而 iPhone 的端侧语音识别是系统级模型，中文质量接近云端，且免费、离线。
final class PhoneASR {

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))

    /// 请求权限（首次调用会弹窗）
    static func requestAuth() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// 把一段 AAC/WAV 的 Data 转成文字。失败返回 nil。
    func transcribe(fileURL: URL, completion: @escaping (String?) -> Void) {
        guard let recognizer, recognizer.isAvailable else {
            completion(nil)
            return
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.shouldReportPartialResults = false
        // 关键：强制端侧识别，不走网络（省流量、离线也能用）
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
}
