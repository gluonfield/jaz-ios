import Foundation

enum OutboxAction: String {
    case retry
    case discard
}

enum TurnRoute: String {
    case steer
    case queue

    var isDirect: Bool { self != .queue }
}

extension SessionRepository {
    nonisolated static func threadPath(_ id: String, _ suffix: String...) -> String {
        pathComponentPath(["v1", "threads", id] + suffix)
    }

    func submitTurn(sessionID: String, request: SubmitTurn) async throws -> TurnSubmission {
        try await client.post(Self.threadPath(sessionID, "turns"), body: request)
    }

    func changeDelivery(_ action: OutboxAction, sessionID: String, requestID: String) async throws {
        try await client.send(Self.threadPath(sessionID, "outbox"), method: "POST", body: [
            "op": action.rawValue, "client_request_id": requestID,
        ])
    }

    func sendBackgroundMessage(sessionID: String, text: String) async throws {
        _ = try await submitTurn(sessionID: sessionID, request: SubmitTurn(text: text, clientRequestID: UUID().uuidString))
    }

    func session(id: String, refreshing current: JazSession? = nil) async throws -> JazSession {
        async let record = sessionRecord(id: id)
        if let current, !current.isBotChat, supportsQueueMutations {
            let queue = try await loadQueue(id: id)
            return try await withThreadQueue(record, embedded: queue)
        }
        return try await withThreadQueue(record)
    }

    func withThreadQueue(_ record: JazSession, embedded: Queue? = nil) async throws -> JazSession {
        guard !record.isBotChat else { return record }
        var session = record
        if let embedded {
            session.apply(embedded)
        } else if supportsQueueMutations {
            session.apply(try await loadQueue(id: record.id))
        }
        return session
    }

    func loadQueue(id: String) async throws -> Queue {
        try await client.get(Self.threadPath(id, "queue"))
    }

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> Queue {
        guard supportsQueueMutations else {
            throw APIError.unsupported("Queue controls are unavailable on this server.")
        }
        return try await client.post(Self.threadPath(sessionID, "queue"), body: mutation)
    }
}

extension SubmitTurn {
    init(
        text: String,
        attachments: [Attachment] = [],
        planRequested: Bool? = nil,
        clientRequestID: String,
        reply: MessageReply? = nil,
        route: TurnRoute = .steer
    ) {
        self.init(
            attachmentIDs: attachments.isEmpty ? nil : attachments.map(\.id),
            clientRequestID: clientRequestID,
            contexts: reply.map { [$0.queueContext] },
            mode: route.rawValue,
            planRequested: planRequested,
            text: text
        )
    }
}
