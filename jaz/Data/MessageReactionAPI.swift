import Foundation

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
