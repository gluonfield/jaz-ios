import Foundation

nonisolated struct MessageReaction: Codable, Hashable, Sendable {
    var emoji: String
    var count: Int
    var reactedByMe: Bool

    enum CodingKeys: String, CodingKey {
        case emoji, count
        case reactedByMe = "reacted_by_me"
    }
}

nonisolated struct MessageReactionsUpdate: Decodable, Sendable {
    var messageID: String
    var reactions: [MessageReaction]

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case reactions
    }
}

nonisolated enum MessageReactionAction: String, Encodable, Sendable {
    case add
    case remove
}
