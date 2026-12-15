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

    func prepareSessionCreation(_ request: CreateThread) throws -> SessionCreation {
        try createThread(request)
    }

    func createThread(_ body: CreateThread) throws -> SessionCreation {
        if body.initialMessage != nil {
            guard capabilities?.createWithInitialMessage == true else {
                throw APIError.unsupported("Opening turns are unavailable on this server.")
            }
            guard body.idempotencyKey?.nilIfEmpty != nil else { throw APIError.invalidResponse }
        }
        return {
            let created: JazSession = try await self.client.post("/v1/threads", body: body)
            guard body.initialMessage == nil || created.openingTurnID?.isEmpty == false else {
                throw APIError.invalidResponse
            }
            self.rememberThreadFiles(created, messages: [])
            return created
        }
    }

    func sessionRecord(id: String) async throws -> JazSession {
        let thread: JazSession = try await client.get(Self.threadPath(id))
        rememberThreadFiles(thread, messages: [])
        return thread
    }

    func moveSession(id: String, toSpaceID spaceID: String?) async throws -> JazSession {
        try await client.patch(Self.threadPath(id), body: ThreadPatch(spaceID: spaceID?.trimmed ?? ""))
    }

    func setSessionArchived(id: String, archived: Bool) async throws -> JazSession {
        try await updateThread(id, state: ThreadUserState(archived: archived))
    }

    func setSessionPinned(id: String, pinned: Bool) async throws -> JazSession {
        try await updateThread(id, state: ThreadUserState(pinned: pinned))
    }

    func markThreadSeen(id: String) async throws -> JazSession {
        try await updateThread(id, state: ThreadUserState(unread: false))
    }

    private func updateThread(_ id: String, state: ThreadUserState) async throws -> JazSession {
        var thread = try await sessionRecord(id: id)
        var patch = state
        if patch.unread == false { patch.lastReadSeq = thread.lastSeq }
        let updated: ThreadUserState = try await client.put(Self.threadPath(id, "user-state"), body: patch)
        thread.archived = updated.archived ?? thread.archived
        thread.pinned = updated.pinned ?? thread.pinned
        thread.unread = updated.unread ?? state.unread ?? thread.unread
        return thread
    }

    func cancelSession(id: String) async throws {
        let receipt: CancelReceipt = try await client.post(Self.threadPath(id, "cancel"))
        guard receipt.threadID == id else { throw APIError.invalidResponse }
    }

    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate {
        try await client.setMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji, action: action)
    }

    func sessionPluginViews(sessionID: String) async throws -> [PluginView] {
        do {
            let response: SessionPluginViews = try await client.get(Self.threadPath(sessionID, "plugin-views"))
            return response.pluginViews ?? []
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView {
        try await client.post(Self.threadPath(sessionID, "plugin-views"), body: request)
    }

    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue {
        do {
            return try await client.get(Self.pluginViewStatePath(sessionID: sessionID, view: view))
        } catch let error as APIError where Self.isMissingRoute(error) {
            return .null
        }
    }

    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws {
        try await client.send(Self.pluginViewStatePath(sessionID: sessionID, view: view), method: "PUT", body: state)
    }

    private static func pluginViewStatePath(sessionID: String, view: PluginView) -> String {
        queryPath(threadPath(sessionID, "plugin-views", "state"), queryItems: view.stateQueryItems)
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
