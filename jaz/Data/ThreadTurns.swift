import Foundation

extension SessionRepository {
    nonisolated static func threadPath(_ id: String, _ suffix: String...) -> String {
        pathComponentPath(["v1", "threads", id] + suffix)
    }

    func submitTurn(sessionID: String, request: SubmitTurn) async throws -> TurnSubmission {
        try await client.post(Self.threadPath(sessionID, "turns"), body: request)
    }

    func sendBackgroundMessage(sessionID: String, text: String) async throws {
        _ = try await submitTurn(sessionID: sessionID, request: SubmitTurn(clientRequestID: UUID().uuidString, text: text))
    }

    func loadQueue(id: String) async throws -> Queue {
        try await client.get(Self.threadPath(id, "queue"))
    }

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> QueueMutationReceipt {
        if case let .append(request) = mutation {
            let receipt = try await submitTurn(sessionID: sessionID, request: request)
            if receipt.replayed {
                return .queue(try await loadQueue(id: sessionID))
            }
            var message = request.waitingPrompt
            message.id = receipt.turn.id
            return .accepted(waiting: receipt.queued ? message : nil)
        }
        guard supportsQueueMutations else {
            throw APIError.unsupported("Queue controls are unavailable on this server.")
        }
        return .queue(try await client.post(Self.threadPath(sessionID, "queue"), body: mutation))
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
            clientRequestID: clientRequestID
        ).normalized
    }
}
