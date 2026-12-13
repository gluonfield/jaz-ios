import Foundation

/// Cloud scopes request IDs to an actor. Local snapshots can omit the actor.
nonisolated func sameTurnActor(_ lhs: String?, _ rhs: String?) -> Bool {
    lhs == nil || rhs == nil || lhs == rhs
}

struct QueuedMessage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var text: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var action: String?
    var contexts: [JSONValue]?
    var quotes: [String]?
    var goalRequested: Bool?
    var clientRequestID: String? = nil
    var actorUserID: String? = nil
    var imageCount: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
        case action, contexts, quotes
        case goalRequested = "goal_requested"
        case clientRequestID = "client_request_id"
        case actorUserID = "actor_user_id"
        case imageCount = "image_count"
    }
}

extension QueuedMessage {
    var normalized: QueuedMessage? {
        var message = self
        message.text = text.trimmed
        guard !id.isEmpty else { return nil }
        let attachments = (attachmentIDs ?? [])
            .map(\.trimmed)
            .filter { !$0.isEmpty }
        message.attachmentIDs = attachments.isEmpty ? nil : attachments
        guard !message.text.isEmpty || !attachments.isEmpty || (imageCount ?? 0) > 0 ||
                contexts?.isEmpty == false || quotes?.contains(where: { !$0.trimmed.isEmpty }) == true ||
                action?.isEmpty == false
        else {
            return nil
        }
        return message
    }

    static func normalized(_ messages: [QueuedMessage]?) -> [QueuedMessage] {
        (messages ?? []).compactMap(\.normalized)
    }
}

enum QueueMutationRequest: Encodable, Sendable {
    case delete(id: String)
    case edit(id: String, text: String)
    case reorder(ids: [String])
    case steer(id: String)

    private enum CodingKeys: String, CodingKey {
        case op, id, ids, message
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .delete(id):
            try container.encode("delete", forKey: .op)
            try container.encode(id, forKey: .id)
        case let .edit(id, text):
            try container.encode("edit", forKey: .op)
            try container.encode(id, forKey: .id)
            try container.encode(["text": text], forKey: .message)
        case let .reorder(ids):
            try container.encode("reorder", forKey: .op)
            try container.encode(ids, forKey: .ids)
        case let .steer(id):
            try container.encode("steer", forKey: .op)
            try container.encode(id, forKey: .id)
        }
    }

    /// Whether the server's `queue` shows this change made to `previous`, so
    /// the server saved it even when its response never arrived.
    func isApplied(in queue: [QueuedMessage]) -> Bool {
        switch self {
        case let .delete(id), let .steer(id):
            return !queue.contains { $0.id == id }
        case let .edit(id, text):
            return queue.first { $0.id == id }?.text == text
        case let .reorder(ids):
            return queue.map(\.id) == ids
        }
    }
}

extension QueueMutationRequest {
    enum Preview {
        case update([QueuedMessage])
        case invalid(String)
        case unchanged
    }

    func preview(in previous: [QueuedMessage]) -> Preview {
        var optimistic = previous
        switch self {
        case let .reorder(ids):
            let currentIDs = previous.map(\.id)
            guard ids.count == currentIDs.count,
                  Set(ids).count == ids.count,
                  Set(ids) == Set(currentIDs)
            else {
                return .invalid("Queued prompts changed. Refresh and try again.")
            }
            if ids == currentIDs {
                return .unchanged
            }
            let byID = Dictionary(uniqueKeysWithValues: zip(currentIDs, previous))
            optimistic = ids.compactMap { byID[$0] }
        case let .delete(id), let .steer(id), let .edit(id, _):
            guard let index = previous.firstIndex(where: { $0.id == id }) else {
                return .invalid("Queued prompts changed. Refresh and try again.")
            }
            if case let .edit(_, text) = self {
                optimistic[index].text = text
            } else {
                optimistic.remove(at: index)
            }
        }
        return .update(optimistic)
    }
}

extension JazSession {
    mutating func apply(_ snapshot: Queue) {
        queuedMessages = snapshot.queue.compactMap(\.prompt)
        pendingSteers = snapshot.pendingSteers.compactMap(\.prompt)
        queueActions = snapshot.allowedActions
        queueRevision = snapshot.revision
    }

    mutating func copyQueue(from other: JazSession) {
        queuedMessages = other.queuedMessages
        pendingSteers = other.pendingSteers
        queueActions = other.queueActions
        queueRevision = other.queueRevision
    }
}

private extension QueuedTurn {
    var prompt: QueuedMessage? {
        QueuedMessage(
            id: id,
            text: message.text,
            attachmentIDs: message.attachmentIDs,
            planRequested: message.planRequested,
            action: message.action,
            contexts: message.contexts,
            quotes: message.quotes,
            goalRequested: message.goalRequested,
            clientRequestID: clientRequestID,
            actorUserID: actorUserID,
            imageCount: message.images?.count
        ).normalized
    }
}

extension SubmitTurn {
    func waitingPrompt(for turn: Turn) -> QueuedMessage {
        QueuedMessage(
            id: turn.id,
            text: text,
            attachmentIDs: attachmentIDs,
            planRequested: planRequested,
            contexts: contexts,
            goalRequested: goalRequested,
            clientRequestID: clientRequestID,
            actorUserID: turn.actorUserID,
            imageCount: images?.count
        )
    }
}
