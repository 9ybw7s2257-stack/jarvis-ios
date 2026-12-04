import SwiftUI

/// 时段卡（照抄饭耳卡片语言）
/// 结构：元信息行（时段 + chevron）→ 正文（前 2 句）→ 底部（句数/字数 + 看原文）
struct TimeSlotCard: View {
    let hour: Int
    let items: [TranscriptStore.Item]
    let todoCount: Int
    var isMeeting: Bool = false

    private var rangeText: String {
        String(format: "%02d:00 - %02d:00", hour, hour + 1)
    }

    private var headline: String {
        let texts = items.map { $0.text }.filter { !$0.isEmpty }
        return texts.first ?? "这一段比较安静"
    }

    private var detail: String {
        let texts = items.map { $0.text }.filter { !$0.isEmpty }
        guard texts.count > 1 else { return "" }
        return texts.dropFirst().prefix(2).joined(separator: " ")
    }

    private var chars: Int {
        items.reduce(0) { $0 + $1.text.count }
    }

    var body: some View {
        DSCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if isMeeting {
                        DSChip(text: "会议", tone: .blue)
                    }
                    DSMetaRow(text: rangeText)
                }
                Text(headline)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DS.ink)
                    .lineLimit(2)
                if detail.isEmpty == false {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(DS.sub)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Label("\(items.count) 句", systemImage: "text.bubble")
                        .font(.system(size: 12))
                        .foregroundStyle(DS.sub)
                    Text("·").foregroundStyle(DS.sub.opacity(0.4))
                    Text("\(chars) 字").font(.system(size: 12)).foregroundStyle(DS.sub)
                    if todoCount > 0 {
                        DSChip(text: "\(todoCount) 件待办", tone: .orange)
                    }
                    Spacer()
                    Text("看原文")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.blue)
                }
            }
        }
    }
}
