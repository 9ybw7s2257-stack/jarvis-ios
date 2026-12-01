import Foundation
import EventKit

/// 日历读取（EventKit 不需要特殊 entitlement，只要 Info.plist 权限声明）
final class CalendarService: ObservableObject {
    @Published var today: [EventKit.EKEvent] = []
    @Published var denied = false

    private let store = EKEventStore()

    func load() async {
        // requestFullAccessToEvents 是 iOS 17 API；16 用 requestAccess(to:)
        var granted = false
        if #available(iOS 17.0, *) {
            granted = (try? await store.requestFullAccessToEvents()) ?? false
        } else {
            granted = (try? await store.requestAccess(to: .event)) ?? false
        }
        if !granted {
            await MainActor.run { self.denied = true }
            return
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? Date()
        let p = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let evs = store.events(matching: p).sorted { $0.startDate < $1.startDate }
        await MainActor.run { self.today = evs; self.denied = false }
    }
}
