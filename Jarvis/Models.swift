import Foundation

struct TodayPayload: Decodable {
    let greeting: String?
    let dateStr: String?
    let userName: String?
    let headline: String?
    let space: SpaceInfo?
    let attention: [AgendaItem]?

    enum CodingKeys: String, CodingKey {
        case greeting
        case dateStr = "date_str"
        case userName = "user_name"
        case headline, space, attention
    }
}

struct SpaceInfo: Decodable {
    let id: String?
    let name: String?
}

struct AgendaItem: Decodable, Identifiable {
    let id: String?
    let title: String?
    let dueAt: String?
    let status: String?

    var stableID: String { id ?? title ?? UUID().uuidString }

    enum CodingKeys: String, CodingKey {
        case id, title, status
        case dueAt = "due_at"
    }
}

struct ChatReply: Decodable {
    let reply: String?
    let conversationId: String?
    let type: String?

    enum CodingKeys: String, CodingKey {
        case reply, type
        case conversationId = "conversation_id"
    }
}

struct MePayload: Decodable {
    let displayName: String?
    let spaceName: String?
    let timezone: String?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case spaceName = "space_name"
        case timezone
    }
}
