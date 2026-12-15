import Foundation
import Observation
import SwiftUI

@Observable
final class MessageReactionStore {
    private struct Key: Hashable {
        var threadID: String
        var messageID: String
    }

    private struct Update {
        var reactions: [MessageReaction]
        var sequence: Int?
        var revision: Int
    }

    private var updates: [Key: Update] = [:]
    @ObservationIgnored private var pending: [Key: UUID] = [:]
    @ObservationIgnored private(set) var revision = 0

    func reactions(threadID: String, messageID: String, snapshot: [MessageReaction]) -> [MessageReaction] {
        updates[Key(threadID: threadID, messageID: messageID)]?.reactions ?? snapshot
    }

    func apply(_ event: SessionEvent, threadID: String) {
        guard let id = event.messageID, let reactions = event.reactions else { return }
        let key = Key(threadID: threadID, messageID: id)
        if let prior = updates[key]?.sequence, let incoming = event.seq, incoming <= prior { return }
        record(reactions, sequence: event.seq, for: key)
    }

    /// The change shows at once, from `snapshot` where the message has no
    /// newer state here; the server's answer confirms it, or a failure takes
    /// it back.
    func set(
        threadID: String, messageID: String, emoji: String, action: MessageReactionAction,
        snapshot: [MessageReaction], connection: ConnectionStore
    ) async throws {
        guard connection.supportsMessageReactions, connection.canWriteWorkspace,
              let repository = connection.repository else { return }
        let key = Key(threadID: threadID, messageID: messageID)
        guard pending[key] == nil else { return }
        let token = UUID()
        pending[key] = token
        defer {
            if pending[key] == token { pending[key] = nil }
        }

        let prior = updates[key]
        record((prior?.reactions ?? snapshot).applying(action, emoji: emoji), sequence: prior?.sequence, for: key)
        let before = revision
        do {
            let response = try await repository.setMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji, action: action)
            let existing = updates[key]
            guard connection.repository === repository, pending[key] == token, (existing?.revision ?? 0) <= before else { return }
            record(response.reactions, sequence: existing?.sequence, for: key)
        } catch {
            if updates[key]?.revision == before {
                withAnimation(MessageMotion.reaction) { updates[key] = prior }
            }
            throw error
        }
    }

    /// Only this page's messages have received fresh reaction state. A newer
    /// event or mutation can arrive while the page is in flight.
    func acceptSnapshot(_ payload: SessionMessagesPayload, through revision: Int) {
        let threadID = payload.session.id
        guard updates.keys.contains(where: { $0.threadID == threadID }) else { return }
        let addresses = (payload.messages ?? []).map(\.messageAddress) + (payload.events ?? []).map(\.messageAddress)
        let page = addresses.reduce(into: [String: [MessageReaction]]()) { page, address in
            if let id = address.reactionID { page[id] = address.reactions }
        }
        for (key, update) in updates where key.threadID == threadID {
            // A change still on its way to the server is newer than any page.
            guard let reactions = page[key.messageID], update.revision <= revision, pending[key] == nil else { continue }
            if let sequence = update.sequence, sequence > (payload.replayCursor ?? 0) { continue }
            // A lifted bubble can still hold the original row after a refresh.
            // Keep its confirmed state available by ID until the thread resets.
            var confirmed = update
            confirmed.reactions = reactions
            if confirmed.sequence != nil { confirmed.sequence = payload.replayCursor }
            updates[key] = confirmed
        }
    }

    func clear() {
        updates = [:]
        pending = [:]
    }

    private func record(_ reactions: [MessageReaction], sequence: Int?, for key: Key) {
        revision += 1
        let update = Update(reactions: reactions, sequence: sequence, revision: revision)
        withAnimation(MessageMotion.reaction) { updates[key] = update }
    }
}
