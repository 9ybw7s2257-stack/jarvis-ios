import Foundation
import ActivityKit

/// 灵动岛 / 锁屏实时活动：显示"正在录音 + 最近一句转写 + 已记 N 句"
struct JarvisActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var sentenceCount: Int
        var lastSentence: String
        var recording: Bool
        var battery: Int
    }

    var startedAt: Date
}
