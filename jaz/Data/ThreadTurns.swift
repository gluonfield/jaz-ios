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

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> Queue {
        guard supportsQueueMutations else {
            throw APIError.unsupported("Queue controls are unavailable on this server.")
        }
        return try await client.post(Self.threadPath(sessionID, "queue"), body: mutation)
    }
}

extension SubmitTurn {
    init(text: String, attachments: [Attachment], planRequested: Bool, clientRequestID: String, reply: MessageReply? = nil) {
        self.init(
            attachmentIDs: attachments.isEmpty ? nil : attachments.map(\.id),
            clientRequestID: clientRequestID,
            contexts: reply.map { [$0.queueContext] },
            planRequested: planRequested,
            text: text
        )
    }
}
