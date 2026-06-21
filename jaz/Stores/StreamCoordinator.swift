import Foundation
import Observation

private let eventReconnectInitialDelay = 1.0
private let eventReconnectMaxDelay = 15.0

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
    var reasoning: String = ""
    var tools: [LiveTool] = []
    var error: String?
    var at: Date = .now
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

    private(set) var activeSessionID: String?
    private(set) var liveTurns: [String: LiveTurn] = [:]
    private(set) var liveEvents: [String: [SessionEvent]] = [:]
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

    func isStreaming(sessionID: String) -> Bool {
        activeSessionID == sessionID && sendTask != nil
    }

    func isCancelling(sessionID: String) -> Bool {
        cancellingSessionIDs.contains(sessionID)
    }

    func subscribeEvents(for sessionID: String) {
        guard eventTasks[sessionID] == nil,
              let repository = connection.repository
        else { return }
        eventTasks[sessionID] = Task { [weak self] in
            var reconnectDelay = eventReconnectInitialDelay

            while !Task.isCancelled {
                do {
                    for try await event in repository.streamEvents(sessionID: sessionID) {
                        if Task.isCancelled { break }
                        reconnectDelay = eventReconnectInitialDelay
                        await self?.handleSessionEvent(event, sessionID: sessionID)
                    }
                    if Task.isCancelled { break }
                    await self?.sessionStore.loadThread(id: sessionID, force: true)
                } catch {
                    if Task.isCancelled { break }
                    await self?.sessionStore.loadThread(id: sessionID, force: true)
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
        eventTasks[sessionID]?.cancel()
        eventTasks[sessionID] = nil
        liveEvents[sessionID] = nil
    }

    func sendMessage(sessionID: String, text: String, planRequested: Bool, attachments: [AttachmentUpload] = [], voice: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let repository = connection.repository else { return }

        sendTask?.cancel()
        activeSessionID = sessionID
        liveTurns[sessionID] = LiveTurn(
            sessionID: sessionID,
            user: trimmed,
            attachments: attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, size: $0.size, uploading: true)
            }
        )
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
        activeSessionID = sessionID
        liveTurns[sessionID] = LiveTurn(sessionID: sessionID, user: trimmed)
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
        await sessionStore.loadThread(id: sessionID, force: true)
        await sessionStore.refreshSessions()
    }

    func answer(sessionID: String, request: InteractiveResponseRequest) async throws {
        guard let repository = connection.repository else { throw APIError.missingRepository }
        try await repository.answerInteractive(sessionID: sessionID, request: request)
        await sessionStore.loadThread(id: sessionID, force: true)
        await sessionStore.refreshSessions()
    }

    func cancel(sessionID: String) async {
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        cancellingSessionIDs.insert(sessionID)
        defer { cancellingSessionIDs.remove(sessionID) }

        if activeSessionID == sessionID {
            sendTask?.cancel()
            sendTask = nil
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
        } catch {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: error.localizedDescription)
            await setLiveError(error.localizedDescription, sessionID: sessionID)
            notifyCriticalError(error.localizedDescription, sessionID: sessionID, context: "Cancel")
        }
        await sessionStore.loadThread(id: sessionID, force: true)
        await sessionStore.refreshSessions()
    }

    func clear() {
        sendTask?.cancel()
        sendTask = nil
        activeSessionID = nil
        liveTurns = [:]
        liveEvents = [:]
        cancellingSessionIDs = []
        for task in eventTasks.values {
            task.cancel()
        }
        eventTasks = [:]
    }

    private func markLiveAttachmentsSettled(sessionID: String) {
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
    }

    private func handleSessionEvent(_ event: SessionEvent, sessionID: String) async {
        notifySessionEventError(event, sessionID: sessionID)

        if event.type == "assistant" {
            if activeSessionID != sessionID {
                await sessionStore.loadThread(id: sessionID, force: true)
                liveEvents[sessionID] = nil
            }
            await sessionStore.refreshSessions()
            return
        }
        liveEvents[sessionID] = SessionEventLogic.merge(liveEvents[sessionID] ?? [], with: event)

        if let acp = event.acp,
           acp.id == sessionID,
           !acp.state.trimmed.isEmpty {
            sessionStore.updateSessionStatus(
                sessionID: sessionID,
                status: acp.state,
                error: acp.error
            )
        }

        let state = SessionEventLogic.normalized(event.acp?.state)
        if event.type == "acp", ["idle", "failed", "cancelled"].contains(state) {
            await sessionStore.loadThread(id: sessionID, force: true)
            liveEvents[sessionID] = nil
            await sessionStore.refreshSessions()
        }
    }

    private func handleAgentStreamEvent(_ event: AgentStreamEvent, sessionID: String) async {
        guard var live = liveTurns[sessionID] else { return }
        switch event.type {
        case "delta":
            live.assistant += event.delta ?? ""
        case "reasoning":
            live.reasoning += event.reasoning ?? ""
        case "tool_call":
            let name = event.toolCall?.function.name ?? event.toolName ?? "tool"
            live.tools.append(
                LiveTool(
                    id: event.toolCall?.id ?? "\(name)-\(live.tools.count)",
                    name: name,
                    arguments: event.toolCall?.function.arguments,
                    result: nil
                )
            )
        case "tool_result":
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
        case "error":
            let message = event.error?.trimmed.isEmpty == false ? event.error?.trimmed : "Something went wrong."
            live.error = message
            notifyCriticalError(message ?? "Something went wrong.", sessionID: sessionID, context: "Stream")
        default:
            break
        }
        liveTurns[sessionID] = live
    }

    private func setLiveError(_ message: String, sessionID: String) async {
        let text = message.trimmed.isEmpty ? "Something went wrong." : message.trimmed
        if var live = liveTurns[sessionID] {
            live.error = text
            liveTurns[sessionID] = live
        }
        notifyCriticalError(text, sessionID: sessionID, context: "Stream")
    }

    private func finishSend(sessionID: String) async {
        sendTask = nil
        activeSessionID = nil
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        await sessionStore.loadThread(id: sessionID, force: true)
        liveEvents[sessionID] = nil
        await sessionStore.refreshSessions()
        if liveTurns[sessionID]?.error == nil {
            liveTurns[sessionID] = nil
        }
    }

    private func notifySessionEventError(_ event: SessionEvent, sessionID: String) {
        guard let message = event.acp?.error?.trimmed, !message.isEmpty else { return }
        // Reconnect noise — these recover automatically via the subscribe
        // loop's backoff. The inline `ErrorNotice` in the transcript still
        // surfaces them; no need to toast.
        if Self.isTransientStreamError(message) {
            let state = event.acp?.state.trimmed.lowercased() ?? ""
            if state != "failed" && state != "cancelled" {
                return
            }
        }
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
