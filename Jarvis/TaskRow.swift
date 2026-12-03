import SwiftUI

struct TaskRow: View {
    let goal: String
    let due: String
    let status: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "circle").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(goal).font(.callout)
                if due.isEmpty == false {
                    Text(TaskRow.pretty(due)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    static func pretty(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var d = f.date(from: iso)
        if d == nil { f.formatOptions = [.withInternetDateTime]; d = f.date(from: iso) }
        guard let date = d else { return "" }
        let out = DateFormatter()
        out.dateFormat = "M月d日 HH:mm"
        out.timeZone = .current
        return out.string(from: date)
    }
}
