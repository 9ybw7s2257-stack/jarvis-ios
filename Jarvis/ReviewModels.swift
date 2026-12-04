import Foundation

struct NoteItem: Decodable, Identifiable {
    let slot: String?
    let summary: String?
    let segments: Int?
    let kind: String?
    var id: String { slot ?? UUID().uuidString }
}

struct NotesResponse: Decodable {
    let day: String?
    let count: Int?
    let notes: [NoteItem]?
}

struct SegmentItem: Decodable, Identifiable {
    let seq: Int64?
    let startedAt: String?
    let text: String?
    var id: String { "\(seq ?? 0)-\(startedAt ?? "")" }

    enum CodingKeys: String, CodingKey {
        case seq, text
        case startedAt = "started_at"
    }
}

struct SegmentsResponse: Decodable {
    let total: Int?
    let count: Int?
    let chars: Int?
    let segments: [SegmentItem]?
}

struct ReviewResult: Decodable {
    let decisions: [String]?
    let tasks: [ReviewTask]?
    let people: [ReviewPerson]?
    let insights: [String]?
}

struct ReviewTask: Decodable, Identifiable {
    let goal: String?
    var id: String { goal ?? UUID().uuidString }
}

struct ReviewPerson: Decodable, Identifiable {
    let name: String?
    let topics: [String]?
    var id: String { name ?? UUID().uuidString }
}

struct ReviewResponse: Decodable {
    let ok: Bool?
    let summary: String?
    let chars: Int?
    let segments: Int?
    let result: ReviewResult?
}

struct NoteNowResponse: Decodable {
    let ok: Bool?
    let slot: String?
    let summary: String?
    let segments: Int?
    let reason: String?
}


struct TaskItem: Decodable, Identifiable {
    let id: String
    let goal: String
    let dueAt: String?
    let status: String?
    let who: String?
    enum CodingKeys: String, CodingKey { case id, goal, status, who; case dueAt = "due_at" }
}

struct TasksToday: Decodable {
    let ok: Bool?
    let count: Int?
    let open: Int?
    let items: [TaskItem]?
}
