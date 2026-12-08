import Foundation
import Observation

private let eventReconnectInitialDelay = 1.0
private let eventReconnectMaxDelay = 15.0
private let liveTurnFlushInterval: Duration = .milliseconds(50)

private enum EventCheckpointError: Error {
    case snapshotUnavailable
}

private struct TrackedTask {
    var token: UUID
    var task: Task<Void, Never>
}

/// A thread's record being fetched, and whether it changed again since.
private struct RecordRefresh {
    var task: Task<Void, Never>
    var stale = false
}

/// A thread's transcript being loaded, and whether someone has asked for it
/// again since the load began.
private struct Reconciliation {
    var token: UUID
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
        let id: UUID
        let task: Task<Void, Never>
        let acknowledgement: AsyncStream<Void>
        var isStreaming = true
    }

    private var eventSubscriptions: [String: TrackedTask] = [:]
    private var activeSends: [String: [ActiveSend]] = [:]
    private var liveFlushTasks: [String: Task<Void, Never>] = [:]
    private var pendingAssistantDeltas: [String: String] = [:]
    private var pendingReasoningDeltas: [String: String] = [:]
    private var reconciliationTasks: [String: Reconciliation] = [:]
    private var recordRefreshes: [String: RecordRefresh] = [:]

    private var outbox = SentMessageOutbox()
    private(set) var liveEvents: [String: [SessionEvent]] = [:]
    private(set) var liveEventActivity: [String: ParsedTimestamp] = [:]
    private(set) var liveTurnRevisions: [String: Int] = [:]
    private(set) var swarmRevisions: [String: Int] = [:]
    private(set) var liveEventRevisions: [String: Int] = [:]
    private(set) var cancellingSessionIDs: Set<String> = []

    init(connection: ConnectionStore, sessionStore: SessionStore, toastStore: ToastStore) {
        self.connection = connection
        self.sessionStore = sessionStore
        self.toastStore = toastStore
        sessionStore.onTranscriptChange = { [weak self] sessionID in
            self?.settle(sessionID)
        }
    }

    /// The thread's newest send still on screen: the turn this device is
    /// streaming, or the last message waiting on its stored copy.
    func liveTurn(for sessionID: String) -> LiveTurn? {
        sends(for: sessionID).last
    }

    /// Every message sent from this device that the thread's stored messages
    /// do not hold yet, oldest first.
    func sends(for sessionID: String) -> [LiveTurn] {
        trackedSends(for: sessionID).filter(\.isShown)
    }

    /// Also includes a queue submission that can reach history before
    /// its optimistic bubble would be shown.
    func trackedSends(for sessionID: String) -> [LiveTurn] {
        outbox.turns(in: sessionID)
    }

    /// The send each of the thread's stored messages came from, by message
    /// sequence, so a chat can keep drawing the message as the row it sent.
    func sentIdentities(for sessionID: String) -> [Int: UUID] {
        outbox.identities[sessionID] ?? [:]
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
        activeSends[sessionID]?.contains(where: \.isStreaming) ?? false
    }

    func isCancelling(sessionID: String) -> Bool {
        cancellingSessionIDs.contains(sessionID)
    }

    func openThread(_ sessionID: String) async {
        if let cursor = sessionStore.restoreCheckpointedThread(id: sessionID) {
            subscribeEvents(for: sessionID, afterSeq: cursor)
            return
        }
        if !connection.isCloud,
           let cached = sessionStore.hydrateCachedThread(id: sessionID),
           cached.canWarmSyncLocally {
            subscribeEvents(for: sessionID, afterSeq: cached.resumeSeq)
            await sessionStore.syncCachedLocalThread(id: sessionID)
            return
        }
        await sessionStore.loadThread(id: sessionID)
        let detail = sessionStore.details[sessionID]
        subscribeEvents(for: sessionID, afterSeq: connection.supportsSSECheckpoint ? detail?.replayCursor : detail?.resumeSeq)
    }

    func subscribeEvents(for sessionID: String, afterSeq: Int?) {
        guard !Task.isCancelled,
              eventSubscriptions[sessionID] == nil,
              let repository = connection.repository
        else { return }
        let token = UUID()
        let checkpointed = connection.supportsSSECheckpoint
        let task = Task { [weak self] in
            var reconnectDelay = eventReconnectInitialDelay
            var lastSeenSeq = afterSeq

            while !Task.isCancelled {
                do {
                    if checkpointed, lastSeenSeq == nil {
                        lastSeenSeq = try await self?.loadCheckpoint(for: sessionID)
                    }
                    for try await event in repository.streamEvents(sessionID: sessionID, afterSeq: lastSeenSeq) {
                        guard !Task.isCancelled, let self, self.connection.repository === repository else { break }
                        if checkpointed {
                            guard let seq = event.seq, seq > (lastSeenSeq ?? 0) else { continue }
                            lastSeenSeq = try await self.applyCheckpointedEvent(event, sequence: seq, sessionID: sessionID)
                        } else {
                            await self.handleSessionEvent(event, sessionID: sessionID)
                            if let seq = event.seq { lastSeenSeq = max(lastSeenSeq ?? 0, seq) }
                        }
                        reconnectDelay = eventReconnectInitialDelay
                    }
                } catch {
                    // A failed read or an incomplete stream retries from the last applied event.
                }
                guard !Task.isCancelled, self?.connection.repository === repository else { break }
                self?.swarmRevisions[sessionID, default: 0] += 1
                if !checkpointed { await self?.reconcileSession(sessionID) }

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
        let buffered = liveEvents[sessionID] ?? []
        let hadEvents = !buffered.isEmpty || liveEventActivity[sessionID] != nil
        subscription?.task.cancel()
        let numbered = buffered.filter { $0.seq != nil }
        if !numbered.isEmpty {
            let maxSeq = numbered.compactMap(\.seq).max()
            sessionStore.applyIncrementalEvents(numbered, for: sessionID, cursor: maxSeq, coalesced: false)
        }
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
        voice: Bool = false,
        reply: MessageReply? = nil
    ) -> Task<Void, Never>? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connection.canWriteWorkspace,
              !trimmed.isEmpty || !attachments.isEmpty,
              let repository = connection.repository else {
            return nil
        }

        flushPendingLiveText(sessionID: sessionID)
        let turn = track(
            sessionID: sessionID,
            user: trimmed,
            reply: reply,
            payload: SendPayload(attachments: attachments, planRequested: planRequested, voice: voice, route: .stream)
        )
        return stream(turn, repository: repository)
    }

    /// Sends a message to a thread that is running a turn. It waits in the
    /// thread's queue, or with `now` goes into the running turn. Until the
    /// server has it the message is kept here, and it stays, marked not
    /// sent, if the server never takes it. The task returns why it failed.
    @discardableResult
    func queueMessage(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload],
        now: Bool = false,
        reply: MessageReply? = nil
    ) -> Task<String?, Never> {
        let trimmed = text.trimmed
        guard connection.canWriteWorkspace else {
            return Task { ConnectionStore.viewerReadOnlyMessage }
        }
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            return Task { nil }
        }
        let turn = track(
            sessionID: sessionID,
            user: trimmed,
            reply: reply,
            payload: SendPayload(attachments: attachments, planRequested: planRequested, voice: false, route: .queue(now: now)),
            isShown: false
        )
        return Task { [weak self] in
            await self?.queue(turn)
        }
    }

    /// Sends again a message the server never took. It goes where a message
    /// sent now would: to the end of the chat.
    func retry(sessionID: String, sendID: UUID) {
        guard connection.canWriteWorkspace,
              let repository = connection.repository,
              let (turn, payload) = outbox.restart(sendID, in: sessionID)
        else { return }
        liveTurnRevisions[sessionID, default: 0] += 1
        switch payload.route {
        case .stream:
            stream(turn, repository: repository)
        case .queue:
            Task { [weak self] in
                _ = await self?.queue(turn)
            }
        }
    }

    /// Deletes a message the server never took.
    func discard(sessionID: String, sendID: UUID) {
        guard let turn = outbox.turn(sendID, in: sessionID), case .failed = turn.delivery else { return }
        remove(turn)
    }

    /// Starts the turn's stream, after the send before it in its thread.
    @discardableResult
    private func stream(_ turn: LiveTurn, repository: any SessionRepository) -> Task<Void, Never> {
        let sessionID = turn.sessionID
        let previous = activeSends[sessionID]?.last
        let (acknowledgement, acknowledge) = AsyncStream<Void>.makeStream()
        sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")
        let task = Task { [weak self] in
            defer { acknowledge.finish() }
            if let previous {
                // A follow-up may replace the response stream after admission.
                var waiting = previous.acknowledgement.makeAsyncIterator()
                if await waiting.next() != nil, !Task.isCancelled {
                    previous.task.cancel()
                }
            }
            await self?.deliver(turn, repository: repository, acknowledge: acknowledge)
        }
        activeSends[sessionID, default: []].append(ActiveSend(id: turn.sendID, task: task, acknowledgement: acknowledgement))
        return task
    }

    private func queue(_ turn: LiveTurn) async -> String? {
        let sessionID = turn.sessionID
        guard let payload = outbox.payload(turn.sendID, in: sessionID), case let .queue(now) = payload.route else { return nil }
        // A prompt that reaches the queue at once shows there alone; one
        // still on its way after this long shows in the chat meanwhile.
        let reveal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.update(turn) { $0.isShown = true }
        }
        defer { reveal.cancel() }
        let deliver = now ? sessionStore.sendPromptNow : sessionStore.queuePrompt
        let requestID = turn.sendID.uuidString
        let error = await deliver(sessionID, turn.user, payload.planRequested, payload.attachments, requestID, turn.reply)
        let inQueue = sessionStore.queuedMessages(for: sessionID).contains { $0.clientRequestID == requestID }
        if error == nil, !connection.isCloud || inQueue {
            // The thread's queue shows it from here.
            remove(turn)
            return nil
        }
        // A sent prompt that skipped the waiting queue stays until the transcript records it.
        update(turn) { $0.end(failure: error) }
        if error == nil {
            await reconcileSession(sessionID)
        }
        return error
    }

    private func deliver(
        _ turn: LiveTurn,
        repository: any SessionRepository,
        acknowledge: AsyncStream<Void>.Continuation
    ) async {
        let sessionID = turn.sessionID
        var accepted = false
        var failure = "The server didn’t confirm this message."
        do {
            try Task.checkCancellation()
            guard let payload = outbox.payload(turn.sendID, in: sessionID) else { throw CancellationError() }
            let uploaded: [Attachment]
            if let arrived = payload.uploaded {
                uploaded = arrived
            } else {
                uploaded = try await sessionStore.uploads.uploaded(payload.attachments, sessionID: sessionID) { index, attachment in
                    update(turn) {
                        $0.attachments[index] = LiveAttachment(
                            id: attachment.id, name: attachment.name, uri: attachment.uri,
                            mimeType: attachment.mimeType ?? $0.attachments[index].mimeType,
                            size: attachment.size ?? $0.attachments[index].size,
                            serverPath: attachment.serverPath, uploading: false
                        )
                    }
                }
                outbox.setUploaded(uploaded, for: turn.sendID, in: sessionID)
            }
            try Task.checkCancellation()
            let request = SendMessageRequest(
                message: turn.user, attachmentIDs: uploaded.map(\.id), planRequested: payload.planRequested,
                voice: payload.voice, clientRequestID: turn.sendID.uuidString, contexts: turn.reply.map { [$0] }
            )
            events: for try await event in repository.streamMessage(sessionID: sessionID, request: request) {
                if Task.isCancelled { break }
                switch event.type {
                case "accepted":
                    accepted = true
                    update(turn) { $0.accept() }
                    acknowledge.yield(())
                    acknowledge.finish()
                case "error" where !accepted:
                    failure = event.error?.trimmed.nilIfEmpty ?? "Something went wrong."
                    break events
                default:
                    if isLatest(turn) {
                        handleAgentStreamEvent(event, sessionID: sessionID)
                    }
                }
            }
        } catch is CancellationError {
            failure = Self.stoppedBeforeSending
        } catch {
            failure = error.localizedDescription
        }
        acknowledge.finish()
        await finishSend(turn, failure: accepted ? nil : failure)
    }

    private static let stoppedBeforeSending = "Stopped before it was sent."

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
        let stopped = outbox.turns(in: sessionID).last

        if let active = activeSends.removeValue(forKey: sessionID) {
            for send in active {
                send.task.cancel()
            }
            flushPendingLiveText(sessionID: sessionID)
            // A stopped send is over. One the server had not taken stays,
            // not sent, for the person to send again or delete.
            for send in active {
                update(send.id, in: sessionID) { $0.end(failure: Self.stoppedBeforeSending) }
            }
        }

        guard let repository = connection.repository else {
            let message = APIError.missingRepository.localizedDescription
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: message)
            setLiveError(message, sessionID: sessionID)
            return
        }
        do {
            try await repository.cancelSession(id: sessionID)
            if let stopped, isLatest(stopped) {
                liveEvents[sessionID] = nil
                liveEventActivity[sessionID] = nil
                liveEventRevisions[sessionID, default: 0] += 1
            }
        } catch {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: error.localizedDescription)
            if let stopped, isLatest(stopped) {
                setLiveError(error.localizedDescription, sessionID: sessionID)
            }
            notifyCriticalError(error.localizedDescription, sessionID: sessionID, context: "Cancel")
        }
        await reconcileSession(sessionID)
    }

    func clear() {
        for sends in activeSends.values {
            for send in sends {
                send.task.cancel()
            }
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
        outbox = SentMessageOutbox()
        liveEvents = [:]
        liveEventActivity = [:]
        liveTurnRevisions = [:]
        liveEventRevisions = [:]
        cancellingSessionIDs = []
        for subscription in eventSubscriptions.values {
            subscription.task.cancel()
        }
        eventSubscriptions = [:]
        swarmRevisions = [:]
    }

    /// Whether `turn` is the newest send of its thread, whose reply the
    /// thread is drawing.
    private func isLatest(_ turn: LiveTurn) -> Bool {
        outbox.turns(in: turn.sessionID).last?.sendID == turn.sendID
    }

    private func update(_ turn: LiveTurn, _ change: (inout LiveTurn) -> Void) {
        update(turn.sendID, in: turn.sessionID, change)
    }

    /// Changes a send still on screen; one that has left stays gone.
    private func update(_ sendID: UUID, in sessionID: String, _ change: (inout LiveTurn) -> Void) {
        guard outbox.update(sendID, in: sessionID, change) else { return }
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    /// Changes the turn this device is streaming.
    private func updateLiveTurn(_ sessionID: String, _ change: (inout LiveTurn) -> Void) {
        guard let sendID = outbox.turns(in: sessionID).last?.sendID else { return }
        update(sendID, in: sessionID, change)
    }

    private func remove(_ turn: LiveTurn) {
        outbox.remove(turn.sendID, in: turn.sessionID)
        liveTurnRevisions[turn.sessionID, default: 0] += 1
    }

    /// Puts a message in its thread's outbox, where it shows from now on.
    private func track(
        sessionID: String,
        user: String,
        reply: MessageReply?,
        payload: SendPayload,
        isShown: Bool = true
    ) -> LiveTurn {
        // Photos show from the phone while they upload.
        for attachment in payload.attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        let transcriptMatch: LiveTurn.TranscriptMatch = if !connection.isCloud {
            .textAndAttachments
        } else if user.isEmpty {
            .attachmentNote
        } else {
            .text
        }
        let turn = LiveTurn(
            sessionID: sessionID,
            user: user,
            reply: reply,
            persistedThroughSequence: sessionStore.details[sessionID]?.messages.map(\.seq).max() ?? 0,
            attachments: payload.attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, mimeType: $0.mimeType, size: $0.size, uploading: true)
            },
            transcriptMatch: transcriptMatch,
            isShown: isShown
        )
        outbox.add(turn, payload: payload)
        liveTurnRevisions[sessionID, default: 0] += 1
        return turn
    }

    /// Hands each finished send over to its stored copy, once the thread's
    /// stored messages hold it.
    private func settle(_ sessionID: String) {
        guard outbox.settle(sessionID, against: sessionStore.details[sessionID]?.messages ?? []) else { return }
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    private func loadCheckpoint(for sessionID: String, covering sequence: Int = 0) async throws -> Int {
        var previous = sessionStore.details[sessionID]?.replayCursor
        while !Task.isCancelled {
            guard await sessionStore.loadThread(id: sessionID),
                  let cursor = sessionStore.details[sessionID]?.replayCursor else { break }
            if cursor >= sequence { return cursor }
            guard cursor > (previous ?? -1) else { break }
            previous = cursor
        }
        throw EventCheckpointError.snapshotUnavailable
    }

    private func applyCheckpointedEvent(_ event: SessionEvent, sequence: Int, sessionID: String) async throws -> Int {
        switch event.type {
        case "queue_updated":
            guard await sessionStore.refreshSession(id: sessionID) else {
                throw EventCheckpointError.snapshotUnavailable
            }
            return sequence
        case "session", "assistant", "agent_switch":
            break
        case _ where Self.isTerminal(event):
            break
        default:
            await handleSessionEvent(event, sessionID: sessionID)
            return sequence
        }

        let cursor = try await loadCheckpoint(for: sessionID, covering: sequence)
        notifySessionEventError(event, sessionID: sessionID)
        discardLiveEvents(through: cursor, sessionID: sessionID)
        settle(sessionID)
        return cursor
    }

    private func discardLiveEvents(through cursor: Int, sessionID: String) {
        guard let events = liveEvents[sessionID] else { return }
        let remaining = events.filter { ($0.seq ?? Int.max) > cursor }
        guard remaining != events else { return }
        liveEvents[sessionID] = remaining.isEmpty ? nil : remaining
        liveEventActivity[sessionID] = ThreadDetail.latestActivity(events: remaining, activity: [])
        liveEventRevisions[sessionID, default: 0] += 1
    }

    private static func isTerminal(_ event: SessionEvent) -> Bool {
        ["acp", "room_message"].contains(event.type) &&
            ["idle", "failed", "cancelled", "interrupted"].contains(SessionEventLogic.normalized(event.acp?.state))
    }

    private func handleSessionEvent(_ event: SessionEvent, sessionID: String) async {
        if event.type == "swarm_updated" {
            swarmRevisions[sessionID, default: 0] += 1
            return
        }
        if event.type == "message_reactions_updated" {
            sessionStore.messageReactions.apply(event, threadID: sessionID)
            return
        }

        notifySessionEventError(event, sessionID: sessionID)

        if event.type == "queue_updated" {
            refreshRecord(sessionID)
            return
        }
        if event.type == "session" {
            refreshRecord(sessionID)
            // Jaz Cloud reports a message it recorded this way. One sent from
            // here and waiting on its copy loads the thread to find it.
            if connection.isCloud, outbox.turns(in: sessionID).contains(where: { $0.ended && $0.delivery == .accepted }) {
                Task { await reconcileSession(sessionID) }
            }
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
        if let seq = event.seq {
            sessionStore.persistStreamingSnapshot(for: sessionID, liveEvents: liveEvents[sessionID] ?? [], cursor: seq)
        }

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

        if Self.isTerminal(event) {
            await reconcileSession(sessionID)
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveEventRevisions[sessionID, default: 0] += 1
        }
    }

    private func handleAgentStreamEvent(_ event: AgentStreamEvent, sessionID: String) {
        switch event.type {
        case "delta":
            enqueueLiveText(sessionID: sessionID, assistant: event.delta)
            return
        case "reasoning":
            enqueueLiveText(sessionID: sessionID, reasoning: event.reasoning)
            return
        case "tool_call":
            flushPendingLiveText(sessionID: sessionID)
            let name = event.toolCall?.function.name ?? event.toolName ?? "tool"
            updateLiveTurn(sessionID) { live in
                live.tools.append(
                    LiveTool(
                        id: event.toolCall?.id ?? "\(name)-\(live.tools.count)",
                        name: name,
                        arguments: event.toolCall?.function.arguments,
                        result: nil
                    )
                )
            }
            return
        case "tool_result":
            flushPendingLiveText(sessionID: sessionID)
            updateLiveTurn(sessionID) { live in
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
            }
            return
        case "error":
            setLiveError(event.error ?? "", sessionID: sessionID)
            return
        default:
            return
        }
    }

    private func setLiveError(_ message: String, sessionID: String) {
        flushPendingLiveText(sessionID: sessionID)
        let text = message.trimmed.isEmpty ? "Something went wrong." : message.trimmed
        updateLiveTurn(sessionID) { $0.responseError = text }
        notifyCriticalError(text, sessionID: sessionID, context: "Stream")
    }

    /// Ends a send. `failure` says why the server never took the message.
    /// Its message stays on screen either way: taken, until the thread's
    /// stored messages hold its copy; not taken, until the person sends it
    /// again or deletes it.
    private func finishSend(_ turn: LiveTurn, failure: String?) async {
        let sessionID = turn.sessionID
        guard let index = activeSends[sessionID]?.firstIndex(where: { $0.id == turn.sendID }) else { return }
        activeSends[sessionID]?[index].isStreaming = false
        defer {
            activeSends[sessionID]?.removeAll { $0.id == turn.sendID }
            if activeSends[sessionID]?.isEmpty == true { activeSends[sessionID] = nil }
        }
        flushPendingLiveText(sessionID: sessionID)
        await reconcileSession(sessionID)
        // The message's rise from the composer finishes before its stored
        // copy takes its place.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: turn.at))
        guard activeSends[sessionID]?.contains(where: { $0.id == turn.sendID }) == true else { return }
        if isLatest(turn) {
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveEventRevisions[sessionID, default: 0] += 1
        }
        update(turn) { $0.end(failure: failure) }
        settle(sessionID)
        if let failure, outbox.turn(turn.sendID, in: sessionID) != nil {
            notifyCriticalError(failure, sessionID: sessionID, context: "Stream")
        }
    }

    /// Loads the thread's transcript. A caller that arrives while a load is
    /// under way gets one that began after it asked: the load in flight may
    /// have read the thread before the message or reply the caller is
    /// waiting for was stored.
    private func reconcileSession(_ sessionID: String) async {
        if let running = reconciliationTasks[sessionID] {
            reconciliationTasks[sessionID]?.stale = true
            await running.task.value
            return
        }

        let token = UUID()
        let checkpointed = connection.supportsSSECheckpoint
        let task = Task { @MainActor [weak self, sessionStore] in
            repeat {
                if self?.reconciliationTasks[sessionID]?.token == token {
                    self?.reconciliationTasks[sessionID]?.stale = false
                }
                // A latest-page read can jump past messages during a Cloud
                // replay backlog. Extend the transcript from its cursor.
                await sessionStore.loadThread(id: sessionID, force: !checkpointed)
                guard !Task.isCancelled else { return }
            } while self?.reconciliationTasks[sessionID]?.token == token && self?.reconciliationTasks[sessionID]?.stale == true
            await sessionStore.refreshSessions()
        }
        reconciliationTasks[sessionID] = Reconciliation(token: token, task: task)
        await task.value
        if reconciliationTasks[sessionID]?.token == token {
            reconciliationTasks[sessionID] = nil
        }
        // A send that ended while its copy was already stored leaves here.
        settle(sessionID)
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
        updateLiveTurn(sessionID) { live in
            live.appendAssistant(assistant)
            live.appendReasoning(reasoning)
        }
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
