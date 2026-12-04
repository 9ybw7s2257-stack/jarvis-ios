import SwiftUI

/// 今日语境卡：原「数据」页的内容，拆到今天就近展示
/// （日程 / 步数 / 位置，一眼看完今天的外部上下文）
struct TodayContextCard: View {
    @StateObject private var cal = CalendarService()
    @StateObject private var health = HealthService()
    @StateObject private var loc = LocationService()

    var body: some View {
        DSCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.blue)
                    Text("今天的语境")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DS.ink)
                    Spacer()
                    Button {
                        Task {
                            await cal.load()
                            await health.load()
                            loc.start()
                        }
                    } label: {
                        Text("刷新").font(.system(size: 11)).foregroundStyle(DS.blue)
                    }
                    .buttonStyle(.plain)
                }

                // 日程
                if cal.denied {
                    row("日程", "未授权")
                } else if cal.today.isEmpty {
                    row("日程", "今天没有日程")
                } else {
                    ForEach(cal.today.prefix(2), id: \.eventIdentifier) { e in
                        HStack(spacing: 8) {
                            DSChip(text: Self.hhmm(e.startDate), tone: .blue)
                            Text(e.title ?? "")
                                .font(.system(size: 13))
                                .foregroundStyle(DS.ink)
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                }

                Divider().background(DS.line)

                HStack(spacing: 14) {
                    metric("步数", health.steps >= 0 ? "\(health.steps)" : "—")
                    metric("心率", health.heartRate > 0 ? "\(health.heartRate)" : "—")
                    metric("位置", loc.place.isEmpty ? "—" : loc.place)
                }
            }
        }
        .task {
            await cal.load()
            await health.load()
            loc.start()
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 12)).foregroundStyle(DS.sub)
            Spacer()
            Text(v).font(.system(size: 13)).foregroundStyle(DS.ink).lineLimit(1)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(DS.sub)
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DS.ink)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
