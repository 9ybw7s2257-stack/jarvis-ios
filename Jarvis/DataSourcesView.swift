import SwiftUI

/// 「数据」页：手机数据接入状态（日历 / 位置 / 健康 / 运动 / 通知 / 灵动岛）
struct DataSourcesView: View {
    @StateObject private var cal = CalendarService()
    @StateObject private var loc = LocationService()
    @StateObject private var health = HealthService()
    @StateObject private var notify = NotifyCenter()

    var body: some View {
        NavigationStack {
            List {
                Section("通知") {
                    LabeledContent("通知权限", value: notify.authorized ? "已允许" : "未允许")
                    Button("请求通知权限") { Task { await notify.requestAuth() } }
                    Button("测试：30 秒后提醒我") {
                        notify.schedule(after: 30, title: "JARVIS 提醒", body: "这是一条测试提醒")
                    }
                    Button(notify.liveActive ? "关闭灵动岛" : "开启灵动岛实时活动") {
                        if notify.liveActive { notify.stopLive() } else { notify.startLive() }
                    }
                }

                Section("日历（今天）") {
                    if cal.denied {
                        Text("日历权限被拒绝").foregroundStyle(.red)
                    } else if cal.today.isEmpty {
                        Text("今天没有日程").foregroundStyle(.secondary)
                    } else {
                        ForEach(cal.today, id: \.eventIdentifier) { e in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(e.title ?? "").font(.callout)
                                    Text(Self.hhmm(e.startDate)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if e.isAllDay { Text("全天").font(.caption2) }
                            }
                        }
                    }
                    Button("刷新日历") { Task { await cal.load() } }
                }

                Section("位置") {
                    LabeledContent("坐标", value: loc.coord)
                    LabeledContent("状态", value: loc.place)
                    Button("获取当前位置") { loc.start() }
                }

                Section("健康 / 运动") {
                    LabeledContent("今日步数", value: health.steps >= 0 ? "\(health.steps)" : "—")
                    LabeledContent("心率", value: health.heartRate > 0 ? "\(health.heartRate) bpm" : "—")
                    LabeledContent("HealthKit", value: health.healthAvailable ? (health.healthAuthorized ? "已授权" : "未授权") : "不可用")
                    if !health.note.isEmpty {
                        Text(health.note).font(.footnote).foregroundStyle(.orange)
                    }
                    Button("读取健康数据") { Task { await health.load() } }
                }

                Section {
                    Text("闹钟：iOS 不开放读取系统闹钟，无法同步。提醒由 App 本地通知实现。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("数据")
            .task {
                await notify.requestAuth()
                await cal.load()
                await health.load()
                loc.start()
            }
        }
    }

    static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
