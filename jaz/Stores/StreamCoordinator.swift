import Foundation
import Observation

private let eventReconnectInitialDelay = 1.0
private let eventReconnectMaxDelay = 15.0
private let liveTurnFlushInterval: Duration = .milliseconds(50)

struct LiveTool: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var arguments: String?
    var result: String?
}

struct LiveTurn: Hashable, Sendable {
    var sessionID: String
    var user: String
    var attachments: [LiveAttachment] = []
    var assistant: String = ""
    var assistantMarkdownChunks: [String] = []
    var assistantMarkdownTail: String = ""
    var reasoning: String = ""
    var tools: [LiveTool] = []
    var error: String?
    var at: Date = .now

    mutating func appendAssistant(_ delta: String) {
        guard !delta.isEmpty else { return }
        assistant += delta
        let split = MarkdownStreamingBuffer.append(delta, to: assistantMarkdownTail)
        assistantMarkdownChunks.append(contentsOf: split.chunks)
        assistantMarkdownTail = split.tail
    }

    mutating func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        reasoning += delta
    }
}

struct LiveAttachment: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var uri: String?
    var mimeType: String?
    var size: Int?
    var serverPath: String?
    var uploading: Bool
}

@MainActor
@Observable
final class StreamCoordinator {
    private let connection: ConnectionStore
    private let sessionStore: SessionStore
    private let toastStore: ToastStore

    private var eventTasks: [String: Task<Void, Never>] = [:]
    private var sendTask: Task<Void, Never>?
    private var liveFlushTasks: [String: Task<Void, Never>] = [:]
    private var pendingAssistantDeltas: [String: String] = [:]
    private var pendingReasoningDeltas: [String: String] = [:]
    private var reconciliationTasks: [String: Task<Void, Never>] = [:]
    private var reconciliationTokens: [String: UUID] = [:]

    private(set) var activeSessionID: String?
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
        activeSessionID == sessionID && sendTask != nil
    }

    func isCancelling(sessionID: String) -> Bool {
        cancellingSessionIDs.contains(sessionID)
    }

    func subscribeEvents(for sessionID: String, afterSeq: Int?) {
        guard eventTasks[sessionID] == nil,
              let repository = connection.repository
        else { return }
        eventTasks[sessionID] = Task { [weak self] in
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

            await MainActor.run { self?.eventTasks[sessionID] = nil }
        }
    }

    func disconnectEvents(for sessionID: String) {
        let hadTask = eventTasks[sessionID] != nil
        let hadEvents = liveEvents[sessionID] != nil || liveEventActivity[sessionID] != nil
        eventTasks[sessionID]?.cancel()
        eventTasks[sessionID] = nil
        liveEvents[sessionID] = nil
        liveEventActivity[sessionID] = nil
        if hadTask || hadEvents {
            liveEventRevisions[sessionID, default: 0] += 1
        }
    }

    func sendMessage(sessionID: String, text: String, planRequested: Bool, attachments: [AttachmentUpload] = [], voice: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let repository = connection.repository else { return }

        sendTask?.cancel()
        flushPendingLiveText(sessionID: sessionID)
        activeSessionID = sessionID
        liveTurns[sessionID] = LiveTurn(
            sessionID: sessionID,
            user: trimmed,
            attachments: attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, size: $0.size, uploading: true)
            }
        )
        liveTurnRevisions[sessionID, default: 0] += 1
        sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")

        sendTask = Task { [weak self] in
            do {
                let uploaded = try await self?.uploadAttachments(
                    attachments,
                    sessionID: sessionID,
                    repository: repository
                ) ?? []
                let request = SendMessageRequest(
                    message: trimmed,
                    attachmentIDs: uploaded.map(\.id),
                    planRequested: planRequested,
                    voice: voice
                )
                for try await event in repository.streamMessage(sessionID: sessionID, request: request) {
                    if Task.isCancelled { break }
                    await self?.handleAgentStreamEvent(event, sessionID: sessionID)
                }
            } catch is CancellationError {
                // Remote cancellation is handled by cancel(sessionID:); do not
                // surface the local stream abort as a failed assistant turn.
            } catch {
                if !Task.isCancelled {
                    await self?.setLiveError(error.localizedDescription, sessionID: sessionID)
                }
            }
            await self?.finishSend(sessionID: sessionID)
        }
    }

    private func uploadAttachments(
        _ attachments: [AttachmentUpload],
        sessionID: String,
        repository: any SessionRepository
    ) async throws -> [Attachment] {
        guard !attachments.isEmpty else { return [] }
        var uploaded: [Attachment] = []
        for attachment in attachments {
            let result = try await repository.uploadAttachment(sessionID: sessionID, attachment: attachment)
            uploaded.append(result)
            if var live = liveTurns[sessionID],
               let index = live.attachments.firstIndex(where: { $0.id == attachment.id }) {
                live.attachments[index] = LiveAttachment(
                    id: result.id,
                    name: result.name,
                    uri: result.uri,
                    mimeType: result.mimeType,
                    size: result.size ?? attachment.size,
                    serverPath: result.serverPath,
                    uploading: false
                )
                liveTurns[sessionID] = live
                liveTurnRevisions[sessionID, default: 0] += 1
            }
        }
        return uploaded
    }

    func runVoiceTurn(
        sessionID: String,
        text: String,
        onAssistantDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard let repository = connection.repository else { throw APIError.missingRepository }

        sendTask?.cancel()
        flushPendingLiveText(sessionID: sessionID)
        activeSessionID = sessionID
        liveTurns[sessionID] = LiveTurn(sessionID: sessionID, user: trimmed)
        liveTurnRevisions[sessionID, default: 0] += 1
        sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")

        var reply = ""
        do {
            let request = SendMessageRequest(
                message: trimmed,
                attachmentIDs: nil,
                planRequested: false,
                voice: true
            )
            for try await event in repository.streamMessage(sessionID: sessionID, request: request) {
                if Task.isCancelled { throw CancellationError() }
                await handleAgentStreamEvent(event, sessionID: sessionID)
                if event.type == "delta" {
                    reply += event.delta ?? ""
                    onAssistantDelta(reply)
                } else if event.type == "error" {
                    throw APIError.http(status: 0, message: event.error ?? "Something went wrong.")
                }
            }
        } catch is CancellationError {
            await finishSend(sessionID: sessionID)
            throw CancellationError()
        } catch {
            await setLiveError(error.localizedDescription, sessionID: sessionID)
            await finishSend(sessionID: sessionID)
            throw error
        }

        await finishSend(sessionID: sessionID)
        return reply
    }

    func sendFallback(sessionID: String, text: String, planRequested: Bool = false, parentVisible: Bool = false) async throws {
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
        guard let repository = connection.repository else { throw APIError.missingRepository }
        try await repository.answerInteractive(sessionID: sessionID, request: request)
        await reconcileSession(sessionID)
    }

    func cancel(sessionID: String) async {
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        cancellingSessionIDs.insert(sessionID)
        defer { cancellingSessionIDs.remove(sessionID) }

        if activeSessionID == sessionID {
            sendTask?.cancel()
            sendTask = nil
            flushPendingLiveText(sessionID: sessionID)
            activeSessionID = nil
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
            liveTurns[sessionID] = nil
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveTurnRevisions[sessionID, default: 0] += 1
            liveEventRevisions[sessionID, default: 0] += 1
        } catch {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: error.localizedDescription)
            await setLiveError(error.localizedDescription, sessionID: sessionID)
            notifyCriticalError(error.localizedDescription, sessionID: sessionID, context: "Cancel")
        }
        await reconcileSession(sessionID)
    }

    func clear() {
        sendTask?.cancel()
        sendTask = nil
        activeSessionID = nil
        for task in liveFlushTasks.values {
            task.cancel()
        }
        for task in reconciliationTasks.values {
            task.cancel()
        }
        liveFlushTasks = [:]
        reconciliationTasks = [:]
        reconciliationTokens = [:]
        pendingAssistantDeltas = [:]
        pendingReasoningDeltas = [:]
        liveTurns = [:]
        liveEvents = [:]
        liveEventActivity = [:]
        liveTurnRevisions = [:]
        liveEventRevisions = [:]
        cancellingSessionIDs = []
        for task in eventTasks.values {
            task.cancel()
        }
        eventTasks = [:]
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

    private func handleSessionEvent(_ event: SessionEvent, sessionID: String) async {
        notifySessionEventError(event, sessionID: sessionID)

        if event.type == "assistant" {
            if activeSessionID != sessionID {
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

        let state = SessionEventLogic.normalized(event.acp?.state)
        if event.type == "acp", ["idle", "failed", "cancelled"].contains(state) {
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

    private func finishSend(sessionID: String) async {
        flushPendingLiveText(sessionID: sessionID)
        sendTask = nil
        activeSessionID = nil
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        await reconcileSession(sessionID)
        liveEvents[sessionID] = nil
        liveEventActivity[sessionID] = nil
        liveEventRevisions[sessionID, default: 0] += 1
        if liveTurns[sessionID]?.error == nil {
            liveTurns[sessionID] = nil
            liveTurnRevisions[sessionID, default: 0] += 1
        }
    }

    private func reconcileSession(_ sessionID: String) async {
        if let task = reconciliationTasks[sessionID] {
            await task.value
            return
        }

        let token = UUID()
        let task = Task { @MainActor [sessionStore] in
            await sessionStore.loadThread(id: sessionID, force: true)
            await sessionStore.refreshSessions()
        }
        reconciliationTokens[sessionID] = token
        reconciliationTasks[sessionID] = task
        await task.value
        if reconciliationTokens[sessionID] == token {
            reconciliationTasks[sessionID] = nil
            reconciliationTokens[sessionID] = nil
        }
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
