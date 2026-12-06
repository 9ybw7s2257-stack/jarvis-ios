import SwiftUI

/// 时段卡（元信息行 + 正文 + 底部统计）
/// 结构：元信息行（时段 + chevron）→ 正文（前 2 句）→ 底部（句数/字数 + 看原文）
struct TimeSlotCard: View {
    static func pad2(_ n: Int) -> String {
        return n < 10 ? "0\(n)" : "\(n)"
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    let hour: Int
    let items: [TranscriptStore.Item]
    let todoCount: Int
    var isMeeting: Bool = false
    @State private var showAll = false

    private var rangeText: String {
        return Self.pad2(hour) + ":00 - " + Self.pad2(hour + 1) + ":00"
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
                if showAll {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { it in
                            HStack(alignment: .top, spacing: 6) {
                                Text(Self.hhmm(it.at))
                                    .font(.system(size: 10))
                                    .foregroundStyle(DS.sub)
                                    .frame(width: 38, alignment: .leading)
                                Text(it.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(DS.ink)
                            }
                        }
                    }
                    .padding(.top, 2)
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
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
                    } label: {
                        Text(showAll ? "收起" : "看原文")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DS.blue)
                    }
                    .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.blue)
                }
            }
        }
    }
}
