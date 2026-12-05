import WidgetKit
import SwiftUI
import AppIntents

// MARK: - 配置（用户长按小组件可勾选内容）

struct JarvisWidgetConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "JARVIS 内容"
    static var description = IntentDescription("选择小组件显示哪些内容")

    @Parameter(title: "服务器", default: "http://k9cbae82.natappfree.cc")
    var server: String

    @Parameter(title: "访问令牌")
    var token: String

    @Parameter(title: "显示今日待办", default: true)
    var showTodos: Bool

    @Parameter(title: "显示今日总结", default: true)
    var showSummary: Bool

    @Parameter(title: "显示录音状态", default: true)
    var showStatus: Bool

    @Parameter(title: "显示最后同步时间", default: false)
    var showSync: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("JARVIS 小组件")
    }
}

// MARK: - 数据

struct JarvisEntry: TimelineEntry {
    let date: Date
    let todos: [String]
    let summary: String
    let lastSync: String?
    let recording: Bool
    let battery: Int
    let ble: Bool
    let ok: Bool
}

struct JarvisClient {
    static func load(config: JarvisWidgetConfig) async -> JarvisEntry {
        // 优先读 App Group 共享域（正式版用户登录后自动可用），读不到才回退到小组件配置
        let shared = UserDefaults(suiteName: "group.com.houmingzhan.jarvis")
        let sharedServer = shared?.string(forKey: "jarvis.server") ?? ""
        let sharedToken = shared?.string(forKey: "jarvis.token") ?? ""
        let rawServer = sharedServer.isEmpty ? config.server : sharedServer
        let rawToken = sharedToken.isEmpty ? config.token : sharedToken
        let base = rawServer.hasSuffix("/") ? String(rawServer.dropLast()) : rawServer
        guard let token = Optional(rawToken), !token.isEmpty else {
            return JarvisEntry(date: Date(), todos: [], summary: "", lastSync: nil, recording: false, battery: -1, ble: false, ok: false)
        }
        var battery = -1
        var ble = false
        if let d = try? await get(base, token, "/v1/watch/status"),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let st = obj["status"] as? [String: Any] {
            battery = (st["battery"] as? Int) ?? -1
            ble = (st["ble"] as? Bool) ?? false
        }
        var todos: [String] = []
        var summary = ""
        var lastSync: String?
        var recording = false

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"

        if let d = try? await get(base, token, "/v1/tasks/today"),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let items = obj["items"] as? [[String: Any]] {
            todos = items.compactMap { $0["goal"] as? String }.prefix(3).map { $0 }
        }
        if let d = try? await get(base, token, "/v1/rec/review?day=\(fmt.string(from: Date()))"),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            summary = (obj["summary"] as? String) ?? ""
        }
        if let d = try? await get(base, token, "/v1/rec/segments?day=\(fmt.string(from: Date()))&limit=1"),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let segs = obj["segments"] as? [[String: Any]], let first = segs.first,
           let iso = first["started_at"] as? String {
            let df = ISO8601DateFormatter()
            df.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let t = df.date(from: iso) {
                let hf = DateFormatter()
                hf.dateFormat = "HH:mm"
                lastSync = hf.string(from: t)
                recording = Date().timeIntervalSince(t) < 300
            }
        }
        let ok = !todos.isEmpty || !summary.isEmpty || lastSync != nil
        return JarvisEntry(date: Date(), todos: todos, summary: summary, lastSync: lastSync, recording: recording, battery: battery, ble: ble, ok: ok)
    }

    private static func get(_ base: String, _ token: String, _ path: String) async throws -> Data {
        guard let url = URL(string: base + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
        return data
    }
}

// MARK: - Provider

struct JarvisProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> JarvisEntry {
        JarvisEntry(date: Date(), todos: ["交车贷", "取快递"], summary: "今天上午主要在处理家里的事。",
                    lastSync: "09:12", recording: true, battery: 82, ble: true, ok: true)
    }

    func snapshot(for configuration: JarvisWidgetConfig, in context: Context) async -> JarvisEntry {
        await JarvisClient.load(config: configuration)
    }

    func timeline(for configuration: JarvisWidgetConfig, in context: Context) async -> Timeline<JarvisEntry> {
        let e = await JarvisClient.load(config: configuration)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(15 * 60)))
    }
}

// MARK: - 视图

@available(iOS 17.0, *)
struct JarvisTodayWidget: Widget {
    let kind = "JarvisTodayWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: JarvisWidgetConfig.self, provider: JarvisProvider()) { entry in
            JarvisWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("JARVIS 今日")
        .description("今日待办、总结、录音状态，内容可自选")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@available(iOS 17.0, *)
struct JarvisWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: JarvisEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles").font(.caption2)
                Text("JARVIS").font(.caption2.bold())
                Spacer()
                if entry.recording {
                    Circle().fill(.red).frame(width: 6, height: 6)
                    Text("录音中").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                if entry.battery >= 0 {
                    Text("\(entry.battery)%").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                if entry.ble {
                    Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 8))
                        .foregroundStyle(.green)
                }
            }
            if !entry.ok {
                Text("打开 App 配置令牌").font(.caption2).foregroundStyle(.secondary)
            } else {
                if family == .systemSmall {
                    smallBody
                } else {
                    largeBody
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(entry.todos.prefix(3), id: \.self) { t in
                HStack(spacing: 4) {
                    Circle().fill(.blue).frame(width: 4, height: 4)
                    Text(t).font(.system(size: 11)).lineLimit(1)
                }
            }
            if let s = entry.lastSync {
                Text("同步 \(s)").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }

    private var largeBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !entry.todos.isEmpty {
                Text("今日待办").font(.system(size: 10).bold()).foregroundStyle(.secondary)
                ForEach(entry.todos.prefix(family == .systemLarge ? 6 : 3), id: \.self) { t in
                    HStack(spacing: 5) {
                        Circle().fill(.blue).frame(width: 5, height: 5)
                        Text(t).font(.system(size: 12)).lineLimit(1)
                    }
                }
            }
            if !entry.summary.isEmpty {
                Text("今日总结").font(.system(size: 10).bold()).foregroundStyle(.secondary)
                Text(entry.summary).font(.system(size: 11)).lineLimit(family == .systemLarge ? 6 : 2)
                    .foregroundStyle(.secondary)
            }
            if let s = entry.lastSync {
                Text("最后同步 \(s)").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }
}
