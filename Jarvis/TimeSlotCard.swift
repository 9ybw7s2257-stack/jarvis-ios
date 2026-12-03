import SwiftUI

/// 时段卡：一个时间段一张卡（聊了什么 / 几句 / 几件待办 / 原文入口）
/// 抄饭耳的「一个时段一张卡」，替代原来的句子列表。
struct TimeSlotCard: View {
    let hour: Int
    let items: [TranscriptStore.Item]
    let todoCount: Int
    var isMeeting: Bool = false

    private var rangeText: String {
        String(format: "%02d:00 - %02d:00", hour, hour + 1)
    }

    private var preview: String {
        let texts = items.map { $0.text }.filter { !$0.isEmpty }
        if texts.isEmpty { return "（这一段没有识别到人声）" }
        return texts.prefix(3).joined(separator: "，")
    }

    private var totalChars: Int {
        items.reduce(0) { $0 + $1.text.count }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if isMeeting {
                    Text("会议").font(.caption2).bold()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15))
                        .clipShape(Capsule())
                }
                Text(rangeText).font(.subheadline).bold()
                Spacer()
                Text("\(items.count) 句").font(.caption).foregroundStyle(.secondary)
                if todoCount > 0 {
                    Text("\(todoCount) 件待办")
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.15))
                        .clipShape(Capsule())
                }
            }
            Text(preview)
                .font(.callout)
                .lineLimit(2)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label("\(totalChars) 字", systemImage: "text.alignleft")
                Spacer()
                Text("看原文 ›").font(.caption).foregroundStyle(.blue)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
