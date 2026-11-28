import Foundation

struct FeedResponse: Decodable, Sendable {
    var items: [FeedItem]?
}

struct FeedItem: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var lastMessage: FeedMessage

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case lastMessage = "last_message"
    }

    var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAutoSlug = trimmedSlug.isEmpty
            || trimmedSlug == id
            || trimmedSlug.hasPrefix("chat-")
            || UUID(uuidString: trimmedSlug) != nil
        if !isAutoSlug {
            return trimmedSlug.replacingOccurrences(of: "-", with: " ")
        }
        if let date = ISODate.time(lastMessage.createdAt) {
            if Calendar.current.isDateInToday(date) {
                return "Chat \(date.formatted(date: .omitted, time: .shortened))"
            }
            return "Chat \(date.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return "New chat"
    }
}

struct FeedMessage: Decodable, Hashable, Sendable {
    var role: String
    var text: String?
    var tools: [FeedMessageTool]?
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case role
        case text
        case tools
        case createdAt = "created_at"
    }
}

struct FeedMessageTool: Decodable, Hashable, Sendable {
    var name: String?
    var detail: String?
}
