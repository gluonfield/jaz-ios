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

extension [MessageReaction] {
    /// What the list becomes once the person gives or takes back an emoji.
    nonisolated func applying(_ action: MessageReactionAction, emoji: String) -> [MessageReaction] {
        var reactions = self
        let index = reactions.firstIndex { $0.emoji == emoji }
        switch (action, index) {
        case let (.add, index?) where !reactions[index].reactedByMe:
            reactions[index].count += 1
            reactions[index].reactedByMe = true
        case (.add, nil):
            reactions.append(MessageReaction(emoji: emoji, count: 1, reactedByMe: true))
        case let (.remove, index?) where reactions[index].reactedByMe:
            reactions[index].count -= 1
            reactions[index].reactedByMe = false
            if reactions[index].count <= 0 { reactions.remove(at: index) }
        default:
            break
        }
        return reactions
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
