import Foundation
import Observation

@Observable
final class MessageReactionStore {
    private struct Key: Hashable {
        var threadID: String
        var messageID: String
    }

    private struct Update {
        var reactions: [MessageReaction]
        var sequence: Int?
        var version = UUID()
    }

    private var updates: [Key: Update] = [:]
    private var pending: [Key: UUID] = [:]

    func reactions(threadID: String, messageID: String, snapshot: [MessageReaction], through sequence: Int?) -> [MessageReaction] {
        guard let update = updates[Key(threadID: threadID, messageID: messageID)] else { return snapshot }
        if let applied = update.sequence, let sequence, applied <= sequence { return snapshot }
        return update.reactions
    }

    func apply(_ event: SessionEvent, threadID: String) {
        guard let id = event.messageID, let reactions = event.reactions else { return }
        let key = Key(threadID: threadID, messageID: id)
        if let prior = updates[key]?.sequence, let incoming = event.seq, incoming <= prior { return }
        updates[key] = Update(reactions: reactions, sequence: event.seq)
    }

    func toggle(threadID: String, messageID: String, emoji: String, connection: ConnectionStore) async throws {
        guard connection.supportsMessageReactions, connection.canWriteWorkspace,
              let repository = connection.repository else { return }
        let key = Key(threadID: threadID, messageID: messageID)
        guard pending[key] == nil else { return }
        let token = UUID()
        pending[key] = token
        let prior = updates[key]?.version
        defer {
            if pending[key] == token { pending[key] = nil }
        }

        let response = try await repository.toggleMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji)
        guard connection.repository === repository, pending[key] == token, updates[key]?.version == prior else { return }
        updates[key] = Update(reactions: response.reactions)
    }

    func discardUnsequenced(threadID: String) {
        updates = updates.filter { $0.key.threadID != threadID || $0.value.sequence != nil }
    }

    func clear() {
        updates = [:]
        pending = [:]
    }
}
