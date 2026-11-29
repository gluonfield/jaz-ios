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

nonisolated struct ToggleMessageReaction: Encodable, Sendable {
    var emoji: String
    let action = "toggle"
}

extension APIClient {
    func toggleMessageReaction(threadID: String, messageID: String, emoji: String) async throws -> MessageReactionsUpdate {
        let path = RemoteSessionRepository.pathComponentPath(["v1", "threads", threadID, "messages", messageID, "reactions"])
        let update: MessageReactionsUpdate = try await post(path, body: ToggleMessageReaction(emoji: emoji))
        guard update.messageID == messageID else { throw APIError.invalidResponse }
        return update
    }
}
