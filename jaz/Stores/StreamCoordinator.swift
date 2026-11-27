import Foundation
import Observation

private let eventReconnectInitialDelay = 1.0
private let eventReconnectMaxDelay = 15.0
private let liveTurnFlushInterval: Duration = .milliseconds(50)

private struct TrackedTask {
    var token: UUID
    var task: Task<Void, Never>
}

/// A thread's record being fetched, and whether it changed again since.
private struct RecordRefresh {
    var task: Task<Void, Never>
    var stale = false
}

@MainActor
@Observable
final class StreamCoordinator {
    private let connection: ConnectionStore
    private let sessionStore: SessionStore
    private let toastStore: ToastStore

    private struct ActiveSend {
        let sessionID: String
        let task: Task<Void, Never>
        let admission: AsyncStream<Void>
    }

    private var eventSubscriptions: [String: TrackedTask] = [:]
    private var activeSends: [UUID: ActiveSend] = [:]
    private var liveFlushTasks: [String: Task<Void, Never>] = [:]
    private var pendingAssistantDeltas: [String: String] = [:]
    private var pendingReasoningDeltas: [String: String] = [:]
    private var reconciliationTasks: [String: TrackedTask] = [:]
    private var recordRefreshes: [String: RecordRefresh] = [:]

    private(set) var liveTurns: [String: LiveTurn] = [:]
    private(set) var liveEvents: [String: [SessionEvent]] = [:]
    private(set) var liveEventActivity: [String: ParsedTimestamp] = [:]
    private(set) var liveTurnRevisions: [String: Int] = [:]
    private(set) var liveEventRevisions: [String: Int] = [:]
    private(set) var cancellingSessionIDs: Set<String> = []

    init(connection: ConnectionStore, sessionStore: SessionStore, toastStore: ToastStore) {
        self.connection = connection
        self.sessionStore = sessionStore
        self.toastStore = toastStore
    }

    func liveTurn(for sessionID: String) -> LiveTurn? {
        liveTurns[sessionID]
    }

    func events(for sessionID: String) -> [SessionEvent] {
        liveEvents[sessionID] ?? []
    }

    /// The tool calls the thread's event stream and this device's send have
    /// delivered, as opposed to those loaded with its record.
    func liveToolIDs(for sessionID: String) -> Set<String> {
        let streamed = events(for: sessionID).flatMap { $0.acp?.toolCalls ?? [] }.map(\.id)
        let sent = liveTurn(for: sessionID)?.tools.map(\.id) ?? []
        return Set(streamed + sent)
    }

    func latestEventActivity(for sessionID: String) -> ParsedTimestamp? {
        liveEventActivity[sessionID]
    }

    func liveTurnRevision(for sessionID: String) -> Int {
        liveTurnRevisions[sessionID] ?? 0
    }

    func liveEventRevision(for sessionID: String) -> Int {
        liveEventRevisions[sessionID] ?? 0
    }

    func isStreaming(sessionID: String) -> Bool {
        activeSends.values.contains { $0.sessionID == sessionID }
    }

    func isCancelling(sessionID: String) -> Bool {
        cancellingSessionIDs.contains(sessionID)
    }

    func subscribeEvents(for sessionID: String, afterSeq: Int?) {
        guard !Task.isCancelled,
              eventSubscriptions[sessionID] == nil,
              let repository = connection.repository
        else { return }
        let token = UUID()
        let task = Task { [weak self] in
            var reconnectDelay = eventReconnectInitialDelay
            var lastSeenSeq = afterSeq

            while !Task.isCancelled {
                do {
                    for try await event in repository.streamEvents(sessionID: sessionID, afterSeq: lastSeenSeq) {
                        if Task.isCancelled { break }
                        reconnectDelay = eventReconnectInitialDelay
                        if let seq = event.seq {
                            lastSeenSeq = max(lastSeenSeq ?? 0, seq)
                        }
                        await self?.handleSessionEvent(event, sessionID: sessionID)
                    }
                    if Task.isCancelled { break }
                    await self?.reconcileSession(sessionID)
                } catch {
                    if Task.isCancelled { break }
                    await self?.reconcileSession(sessionID)
                }

                do {
                    try await Task.sleep(for: .seconds(reconnectDelay))
                } catch {
                    break
                }

                reconnectDelay = min(eventReconnectMaxDelay, reconnectDelay * 2)
            }

            await MainActor.run {
                guard self?.eventSubscriptions[sessionID]?.token == token else { return }
                self?.eventSubscriptions[sessionID] = nil
            }
        }
        eventSubscriptions[sessionID] = TrackedTask(token: token, task: task)
    }

    func disconnectEvents(for sessionID: String) {
        let subscription = eventSubscriptions.removeValue(forKey: sessionID)
        let hadEvents = liveEvents[sessionID] != nil || liveEventActivity[sessionID] != nil
        subscription?.task.cancel()
        liveEvents[sessionID] = nil
        liveEventActivity[sessionID] = nil
        if subscription != nil || hadEvents {
            liveEventRevisions[sessionID, default: 0] += 1
        }
    }

    /// Sends a message. The returned task ends once the send has settled, for
    /// those who wait on it; stopping a send goes through `cancel(sessionID:)`.
    @discardableResult
    func sendMessage(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload] = [],
        voice: Bool = false
    ) -> Task<Void, Never>? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connection.canWriteWorkspace,
              !trimmed.isEmpty || !attachments.isEmpty,
              let repository = connection.repository else {
            return nil
        }

        let previous = liveTurns[sessionID].flatMap { activeSends[$0.sendID] }
        let (admission, admitted) = AsyncStream<Void>.makeStream()
        flushPendingLiveText(sessionID: sessionID)
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        let turn = beginLiveTurn(
            sessionID: sessionID,
            user: trimmed,
            attachments: attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, size: $0.size, uploading: true)
            }
        )

        let task = Task { [weak self] in
            defer { admitted.finish() }
            if let previous {
                // A new prompt may replace the response stream, but the
                // earlier prompt must finish admission first.
                var waiting = previous.admission.makeAsyncIterator()
                _ = await waiting.next()
                if !Task.isCancelled { previous.task.cancel() }
            }
            var submitted = turn
            var unconfirmed: String? = "The server didn’t confirm this message."
            do {
                try Task.checkCancellation()
                guard let uploaded = try await self?.uploadAttachments(
                    attachments,
                    for: turn,
                    repository: repository
                ) else { return }
                submitted.attachments = uploaded
                try Task.checkCancellation()
                let request = SendMessageRequest(
                    message: trimmed,
                    attachmentIDs: uploaded.map(\.id),
                    planRequested: planRequested,
                    voice: voice
                )
                for try await event in repository.streamMessage(sessionID: sessionID, request: request) {
                    if Task.isCancelled { break }
                    if event.type == "accepted" {
                        unconfirmed = nil
                        admitted.finish()
                    } else if event.type == "error", unconfirmed != nil {
                        unconfirmed = event.error?.trimmed.nilIfEmpty ?? "Something went wrong."
                        break
                    } else if self?.liveTurns[sessionID]?.sendID == turn.sendID {
                        await self?.handleAgentStreamEvent(event, sessionID: sessionID)
                    }
                }
            } catch {
                if unconfirmed != nil {
                    unconfirmed = error.localizedDescription
                }
            }
            // Once admitted, the backend owns the turn even if SSE is interrupted.
            await self?.finishSend(submitted, unconfirmed: Task.isCancelled ? nil : unconfirmed)
        }
        activeSends[turn.sendID] = ActiveSend(sessionID: sessionID, task: task, admission: admission)
        return task
    }

    private func uploadAttachments(
        _ attachments: [AttachmentUpload],
        for turn: LiveTurn,
        repository: any SessionRepository
    ) async throws -> [LiveAttachment] {
        let sessionID = turn.sessionID
        var uploaded: [LiveAttachment] = []
        for attachment in attachments {
            try Task.checkCancellation()
            let result = try await repository.uploadAttachment(sessionID: sessionID, attachment: attachment)
            TranscriptImageStore.shared.seedUpload(attachment, as: result.id, sessionID: sessionID)
            let settled = LiveAttachment(
                id: result.id,
                name: result.name,
                uri: result.uri,
                mimeType: result.mimeType,
                size: result.size ?? attachment.size,
                serverPath: result.serverPath,
                uploading: false
            )
            uploaded.append(settled)
            if var live = liveTurns[sessionID],
               live.sendID == turn.sendID,
               let index = live.attachments.firstIndex(where: { $0.id == attachment.id }) {
                live.attachments[index] = settled
                liveTurns[sessionID] = live
                liveTurnRevisions[sessionID, default: 0] += 1
            }
        }
        return uploaded
    }

    func sendFallback(sessionID: String, text: String, planRequested: Bool = false, parentVisible: Bool = false) async throws {
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        try await repository.answerInteractive(
            sessionID: sessionID,
            request: InteractiveResponseRequest(
                requestID: nil,
                optionID: nil,
                text: text,
                planRequested: planRequested,
                parentVisible: parentVisible,
                answers: nil
            )
        )
        await reconcileSession(sessionID)
    }

    func answer(sessionID: String, request: InteractiveResponseRequest) async throws {
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        try await repository.answerInteractive(sessionID: sessionID, request: request)
        await reconcileSession(sessionID)
    }

    func cancel(sessionID: String) async {
        guard connection.canWriteWorkspace else { return }
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        cancellingSessionIDs.insert(sessionID)
        defer { cancellingSessionIDs.remove(sessionID) }
        // A message sent while the stop is under way keeps its own turn.
        let stopped = liveTurns[sessionID]?.sendID

        if isStreaming(sessionID: sessionID) {
            for (id, send) in activeSends where send.sessionID == sessionID {
                send.task.cancel()
                activeSends[id] = nil
            }
            flushPendingLiveText(sessionID: sessionID)
            markLiveAttachmentsSettled(sessionID: sessionID)
        }

        guard let repository = connection.repository else {
            let message = APIError.missingRepository.localizedDescription
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: message)
            await setLiveError(message, sessionID: sessionID)
            return
        }
        do {
            try await repository.cancelSession(id: sessionID)
            if liveTurns[sessionID]?.sendID == stopped {
                liveTurns[sessionID] = nil
                liveEvents[sessionID] = nil
                liveEventActivity[sessionID] = nil
                liveTurnRevisions[sessionID, default: 0] += 1
                liveEventRevisions[sessionID, default: 0] += 1
            }
        } catch {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: error.localizedDescription)
            if liveTurns[sessionID]?.sendID == stopped {
                await setLiveError(error.localizedDescription, sessionID: sessionID)
            }
            notifyCriticalError(error.localizedDescription, sessionID: sessionID, context: "Cancel")
        }
        await reconcileSession(sessionID)
    }

    func clear() {
        for send in activeSends.values {
            send.task.cancel()
        }
        activeSends = [:]
        for task in liveFlushTasks.values {
            task.cancel()
        }
        for trackedTask in reconciliationTasks.values {
            trackedTask.task.cancel()
        }
        liveFlushTasks = [:]
        reconciliationTasks = [:]
        for refresh in recordRefreshes.values {
            refresh.task.cancel()
        }
        recordRefreshes = [:]
        pendingAssistantDeltas = [:]
        pendingReasoningDeltas = [:]
        liveTurns = [:]
        liveEvents = [:]
        liveEventActivity = [:]
        liveTurnRevisions = [:]
        liveEventRevisions = [:]
        cancellingSessionIDs = []
        for subscription in eventSubscriptions.values {
            subscription.task.cancel()
        }
        eventSubscriptions = [:]
    }

    private func markLiveAttachmentsSettled(sessionID: String) {
        flushPendingLiveText(sessionID: sessionID)
        guard var live = liveTurns[sessionID] else { return }
        live.attachments = live.attachments.map { attachment in
            LiveAttachment(
                id: attachment.id,
                name: attachment.name,
                uri: attachment.uri,
                mimeType: attachment.mimeType,
                size: attachment.size,
                serverPath: attachment.serverPath,
                uploading: false
            )
        }
        liveTurns[sessionID] = live
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    private func beginLiveTurn(
        sessionID: String,
        user: String,
        attachments: [LiveAttachment] = []
    ) -> LiveTurn {
        let persistedThroughSequence = sessionStore.details[sessionID]?.messages.map(\.seq).max() ?? 0
        let turn = LiveTurn(
            sessionID: sessionID,
            user: user,
            persistedThroughSequence: persistedThroughSequence,
            attachments: attachments,
            matchesStoredAttachmentIDs: connection.cloudRepository == nil
        )
        liveTurns[sessionID] = turn
        liveTurnRevisions[sessionID, default: 0] += 1
        sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")
        return turn
    }

    private func handleSessionEvent(_ event: SessionEvent, sessionID: String) async {
        notifySessionEventError(event, sessionID: sessionID)

        if event.type == "session" {
            refreshRecord(sessionID)
            return
        }

        if event.type == "assistant" {
            if !isStreaming(sessionID: sessionID) {
                await reconcileSession(sessionID)
                liveEvents[sessionID] = nil
                liveEventActivity[sessionID] = nil
                liveEventRevisions[sessionID, default: 0] += 1
            } else {
                await sessionStore.refreshSessions()
            }
            return
        }
        liveEvents[sessionID] = SessionEventLogic.merge(liveEvents[sessionID] ?? [], with: event)
        liveEventActivity[sessionID] = ParsedTimestamp.latest(
            liveEventActivity[sessionID],
            ParsedTimestamp(raw: event.at)
        )
        liveEventRevisions[sessionID, default: 0] += 1

        if let acp = event.acp,
           acp.id == sessionID,
           !acp.state.trimmed.isEmpty {
            sessionStore.updateSessionStatus(
                sessionID: sessionID,
                status: acp.state,
                error: acp.error,
                attentionAt: event.at
            )
        }

        // A switched agent brings its own modes and plan, which load with the
        // thread.
        if event.type == "agent_switch" {
            await reconcileSession(sessionID)
        }

        let state = SessionEventLogic.normalized(event.acp?.state)
        if event.type == "acp", ["idle", "failed", "cancelled", "interrupted"].contains(state) {
            await reconcileSession(sessionID)
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveEventRevisions[sessionID, default: 0] += 1
        }
    }

    private func handleAgentStreamEvent(_ event: AgentStreamEvent, sessionID: String) async {
        switch event.type {
        case "delta":
            enqueueLiveText(sessionID: sessionID, assistant: event.delta)
            return
        case "reasoning":
            enqueueLiveText(sessionID: sessionID, reasoning: event.reasoning)
            return
        case "tool_call":
            flushPendingLiveText(sessionID: sessionID)
            guard var live = liveTurns[sessionID] else { return }
            let name = event.toolCall?.function.name ?? event.toolName ?? "tool"
            live.tools.append(
                LiveTool(
                    id: event.toolCall?.id ?? "\(name)-\(live.tools.count)",
                    name: name,
                    arguments: event.toolCall?.function.arguments,
                    result: nil
                )
            )
            liveTurns[sessionID] = live
            liveTurnRevisions[sessionID, default: 0] += 1
            return
        case "tool_result":
            flushPendingLiveText(sessionID: sessionID)
            guard var live = liveTurns[sessionID] else { return }
            if let index = live.tools.lastIndex(where: { $0.result == nil }) {
                live.tools[index].result = event.result
            } else {
                live.tools.append(
                    LiveTool(
                        id: "result-\(live.tools.count)",
                        name: event.toolName ?? "tool",
                        arguments: nil,
                        result: event.result
                    )
                )
            }
            liveTurns[sessionID] = live
            liveTurnRevisions[sessionID, default: 0] += 1
            return
        case "error":
            flushPendingLiveText(sessionID: sessionID)
            guard var live = liveTurns[sessionID] else { return }
            let message = event.error?.trimmed.isEmpty == false ? event.error?.trimmed : "Something went wrong."
            live.error = message
            notifyCriticalError(message ?? "Something went wrong.", sessionID: sessionID, context: "Stream")
            liveTurns[sessionID] = live
            liveTurnRevisions[sessionID, default: 0] += 1
            return
        default:
            return
        }
    }

    private func setLiveError(_ message: String, sessionID: String) async {
        flushPendingLiveText(sessionID: sessionID)
        let text = message.trimmed.isEmpty ? "Something went wrong." : message.trimmed
        if var live = liveTurns[sessionID] {
            live.error = text
            liveTurns[sessionID] = live
            liveTurnRevisions[sessionID, default: 0] += 1
        }
        notifyCriticalError(text, sessionID: sessionID, context: "Stream")
    }

    private func finishSend(_ turn: LiveTurn, unconfirmed: String?) async {
        let sessionID = turn.sessionID
        guard activeSends.removeValue(forKey: turn.sendID) != nil else { return }
        flushPendingLiveText(sessionID: sessionID)
        await reconcileSession(sessionID)
        // A bot chat shows the sent message under the live turn's id, and its
        // stored copy keeps that id only while the turn is here: bot pages
        // carry the person's messages alone, so no stored id can be foreseen.
        // The turn stays until the message's rise from the composer is over.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: turn.at))
        let failure = unconfirmed.flatMap { message in
            let messages = sessionStore.details[sessionID]?.messages ?? []
            return turn.storedIndex(in: messages) == nil ? message : nil
        }
        guard let live = liveTurns[sessionID], live.sendID == turn.sendID else {
            if let failure, !Task.isCancelled {
                toastStore.show(failure, style: .danger, context: "Earlier message")
            }
            return
        }
        liveEvents[sessionID] = nil
        liveEventActivity[sessionID] = nil
        liveEventRevisions[sessionID, default: 0] += 1
        if live.error == nil {
            if let failure {
                markLiveAttachmentsSettled(sessionID: sessionID)
                await setLiveError(failure, sessionID: sessionID)
                return
            }
            liveTurns[sessionID] = nil
            liveTurnRevisions[sessionID, default: 0] += 1
        }
    }

    private func reconcileSession(_ sessionID: String) async {
        if let trackedTask = reconciliationTasks[sessionID] {
            await trackedTask.task.value
            return
        }

        let token = UUID()
        let task = Task { @MainActor [sessionStore] in
            await sessionStore.loadThread(id: sessionID, force: true)
            await sessionStore.refreshSessions()
        }
        reconciliationTasks[sessionID] = TrackedTask(token: token, task: task)
        await task.value
        if reconciliationTasks[sessionID]?.token == token {
            reconciliationTasks[sessionID] = nil
        }
    }

    /// A "session" event says only the thread's own record changed: its
    /// title, status, usage, model or queue. A run reports usage many times
    /// a minute, so this fetches the record alone, without holding up the
    /// events behind it: one fetch at a time, and one more after it for
    /// changes that arrived meanwhile.
    private func refreshRecord(_ sessionID: String) {
        guard recordRefreshes[sessionID] == nil else {
            recordRefreshes[sessionID]?.stale = true
            return
        }
        let task = Task { @MainActor [weak self, sessionStore] in
            repeat {
                self?.recordRefreshes[sessionID]?.stale = false
                await sessionStore.refreshSession(id: sessionID)
                // A cleared coordinator may already track a newer fetch.
                guard !Task.isCancelled else { return }
            } while self?.recordRefreshes[sessionID]?.stale == true
            self?.recordRefreshes[sessionID] = nil
        }
        recordRefreshes[sessionID] = RecordRefresh(task: task)
    }

    private func enqueueLiveText(sessionID: String, assistant: String? = nil, reasoning: String? = nil) {
        if let assistant, !assistant.isEmpty {
            pendingAssistantDeltas[sessionID, default: ""] += assistant
        }
        if let reasoning, !reasoning.isEmpty {
            pendingReasoningDeltas[sessionID, default: ""] += reasoning
        }
        guard liveFlushTasks[sessionID] == nil else { return }
        liveFlushTasks[sessionID] = Task { [weak self] in
            try? await Task.sleep(for: liveTurnFlushInterval)
            guard !Task.isCancelled else { return }
            self?.flushPendingLiveText(sessionID: sessionID)
        }
    }

    private func flushPendingLiveText(sessionID: String) {
        liveFlushTasks[sessionID]?.cancel()
        liveFlushTasks[sessionID] = nil

        let assistant = pendingAssistantDeltas.removeValue(forKey: sessionID) ?? ""
        let reasoning = pendingReasoningDeltas.removeValue(forKey: sessionID) ?? ""
        guard !assistant.isEmpty || !reasoning.isEmpty else { return }
        guard var live = liveTurns[sessionID] else { return }
        live.appendAssistant(assistant)
        live.appendReasoning(reasoning)
        liveTurns[sessionID] = live
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    private func notifySessionEventError(_ event: SessionEvent, sessionID: String) {
        guard let message = event.acp?.error?.trimmed, !message.isEmpty else { return }
        let acpID = event.acp?.id.trimmed
        let subject = acpID?.isEmpty == false ? acpID ?? sessionID : sessionID
        notifyCriticalError(
            message,
            sessionID: sessionID,
            context: eventErrorContext(event.acp),
            dedupeSubject: subject
        )
    }

    private static let transientErrorSubstrings: [String] = [
        "json-rpc", "json rpc", "jsonrpc",
        "connection closed", "connection reset", "connection refused",
        "websocket closed", "socket closed", "stream closed",
        "broken pipe", "eof",
    ]

    private static func isTransientStreamError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return transientErrorSubstrings.contains { lower.contains($0) }
    }

    private func notifyCriticalError(
        _ message: String,
        sessionID: String,
        context: String? = nil,
        dedupeSubject: String? = nil
    ) {
        let text = message.trimmed
        guard !text.isEmpty else { return }
        // A thread's events are followed only while it is on screen, where
        // its transcript already draws this error. A toast over it is the
        // same error a second time.
        if eventSubscriptions[sessionID] != nil { return }
        // Reconnect noise — the subscribe / send loops recover automatically.
        // Inline `ErrorNotice` in the transcript still surfaces it; the toast
        // would just pile up while the channel cycles.
        if Self.isTransientStreamError(text) { return }
        let subject = dedupeSubject?.trimmed.isEmpty == false ? dedupeSubject?.trimmed : sessionID
        toastStore.show(
            text,
            style: .danger,
            context: context,
            dedupeKey: "critical:\(sessionID):\(subject ?? sessionID):\(text)"
        )
    }

    private func eventErrorContext(_ acp: ACPEvent?) -> String? {
        for value in [acp?.title, acp?.agent] {
            if let text = value?.trimmed, !text.isEmpty {
                return text
            }
        }
        return nil
    }
}
