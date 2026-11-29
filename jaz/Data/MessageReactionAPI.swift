import Foundation

nonisolated struct SetMessageReaction: Encodable, Sendable {
    var emoji: String
    var action: MessageReactionAction
}

extension APIClient {
    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate {
        let path = RemoteSessionRepository.pathComponentPath(["v1", "threads", threadID, "messages", messageID, "reactions"])
        let update: MessageReactionsUpdate = try await post(path, body: SetMessageReaction(emoji: emoji, action: action))
        guard update.messageID == messageID else { throw APIError.invalidResponse }
        return update
    }
}
