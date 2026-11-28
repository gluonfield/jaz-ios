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

/// A thread's transcript being loaded, and whether someone has asked for it
/// again since the load began.
private struct Reconciliation {
    var token: UUID
    var task: Task<Void, Never>
    var stale = false
}

/// What a send carries besides its words, kept so it can be sent again.
private struct SendPayload {
    enum Route: Equatable {
        /// Starts a turn, or joins the one a bot is running.
        case stream
        /// Waits in the queue of a thread that is running a turn; `now`
        /// delivers it into that turn.
        case queue(now: Bool)
    }

    var attachments: [AttachmentUpload]
    var planRequested: Bool
    var voice: Bool
    var route: Route
    /// The files as the server holds them, once they have arrived; a send
    /// tried again does not upload them twice.
    var uploaded: [Attachment]?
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

    /// Each thread's messages from this device that its stored messages do
    /// not hold yet, oldest first. One leaves only when its stored copy has
    /// loaded or the person deletes it; nothing else takes it off screen.
    private var sends: [String: [LiveTurn]] = [:]
    @ObservationIgnored private var payloads: [UUID: SendPayload] = [:]
    /// The send each stored message came from, by thread and message
    /// sequence, so a chat can keep drawing the message as the row it sent.
    private(set) var sentIdentities: [String: [Int: UUID]] = [:]
    private(set) var liveEvents: [String: [SessionEvent]] = [:]
    private(set) var liveEventActivity: [String: ParsedTimestamp] = [:]
    private(set) var liveTurnRevisions: [String: Int] = [:]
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
        sends[sessionID]?.last(where: \.isShown)
    }

    /// Every message sent from this device that the thread's stored messages
    /// do not hold yet, oldest first.
    func sends(for sessionID: String) -> [LiveTurn] {
        sends[sessionID]?.filter(\.isShown) ?? []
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

        let previous = activeSends[sessionID]?.last
        let (acknowledgement, acknowledge) = AsyncStream<Void>.makeStream()
        flushPendingLiveText(sessionID: sessionID)
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        let turn = track(
            sessionID: sessionID,
            user: trimmed,
            payload: SendPayload(attachments: attachments, planRequested: planRequested, voice: voice, route: .stream)
        )
        sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")
        return stream(turn, after: previous, repository: repository, acknowledgement: acknowledgement, acknowledge: acknowledge)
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
        now: Bool = false
    ) -> Task<String?, Never> {
        let trimmed = text.trimmed
        guard connection.canWriteWorkspace else {
            return Task { ConnectionStore.viewerReadOnlyMessage }
        }
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            return Task { nil }
        }
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        let turn = track(
            sessionID: sessionID,
            user: trimmed,
            payload: SendPayload(attachments: attachments, planRequested: planRequested, voice: false, route: .queue(now: now)),
            hidden: true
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
              let index = sends[sessionID]?.firstIndex(where: { $0.sendID == sendID }),
              var turn = sends[sessionID]?[index],
              case .failed = turn.delivery,
              let payload = payloads[sendID]
        else { return }
        turn.delivery = .sending
        turn.ended = false
        turn.responseError = nil
        turn.at = .now
        sends[sessionID]?.remove(at: index)
        sends[sessionID]?.append(turn)
        liveTurnRevisions[sessionID, default: 0] += 1
        switch payload.route {
        case .stream:
            let previous = activeSends[sessionID]?.last
            let (acknowledgement, acknowledge) = AsyncStream<Void>.makeStream()
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")
            stream(turn, after: previous, repository: repository, acknowledgement: acknowledgement, acknowledge: acknowledge)
        case .queue:
            Task { [weak self] in
                _ = await self?.queue(turn)
            }
        }
    }

    /// Deletes a message the server never took.
    func discard(sessionID: String, sendID: UUID) {
        guard let turn = send(sendID, in: sessionID), case .failed = turn.delivery else { return }
        remove(turn)
    }

    @discardableResult
    private func stream(
        _ turn: LiveTurn,
        after previous: ActiveSend?,
        repository: any SessionRepository,
        acknowledgement: AsyncStream<Void>,
        acknowledge: AsyncStream<Void>.Continuation
    ) -> Task<Void, Never> {
        let sessionID = turn.sessionID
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
        guard let payload = payloads[turn.sendID], case let .queue(now) = payload.route else { return nil }
        // A prompt that reaches the queue at once shows there alone; one
        // still on its way after this long shows in the chat meanwhile.
        let reveal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.update(turn) { $0.hidden = false }
        }
        defer { reveal.cancel() }
        let deliver = now ? sessionStore.sendPromptNow : sessionStore.queuePrompt
        let error = await deliver(sessionID, turn.user, payload.planRequested, payload.attachments)
        guard send(turn.sendID, in: sessionID) != nil else { return error }
        if let error {
            update(turn) {
                $0.delivery = .failed(error)
                $0.ended = true
                $0.hidden = false
                $0.settleAttachments()
            }
            return error
        }
        guard connection.isCloud else {
            // The thread's queue shows it from here.
            remove(turn)
            return nil
        }
        // Jaz Cloud lists no queue, so the message stays in the chat until
        // the thread records it.
        update(turn) {
            $0.delivery = .accepted
            $0.ended = true
            $0.hidden = false
            $0.settleAttachments()
        }
        await reconcileSession(sessionID)
        return nil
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
            guard let payload = payloads[turn.sendID] else { throw CancellationError() }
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
                payloads[turn.sendID]?.uploaded = uploaded
            }
            try Task.checkCancellation()
            let request = SendMessageRequest(
                message: turn.user, attachmentIDs: uploaded.map(\.id), planRequested: payload.planRequested,
                voice: payload.voice, clientRequestID: turn.sendID.uuidString
            )
            events: for try await event in repository.streamMessage(sessionID: sessionID, request: request) {
                if Task.isCancelled { break }
                switch event.type {
                case "accepted":
                    accepted = true
                    update(turn) { $0.delivery = .accepted }
                    acknowledge.yield(())
                    acknowledge.finish()
                case "error" where !accepted:
                    failure = event.error?.trimmed.nilIfEmpty ?? "Something went wrong."
                    break events
                default:
                    if sends[sessionID]?.last?.sendID == turn.sendID {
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
        let stopped = sends[sessionID]?.last?.sendID

        if let active = activeSends.removeValue(forKey: sessionID) {
            for send in active {
                send.task.cancel()
            }
            flushPendingLiveText(sessionID: sessionID)
            // A stopped send is over. One the server had not taken stays,
            // not sent, for the person to send again or delete.
            for send in active {
                update(send.id, in: sessionID) {
                    $0.ended = true
                    $0.settleAttachments()
                    if $0.delivery == .sending {
                        $0.delivery = .failed(Self.stoppedBeforeSending)
                    }
                }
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
            if sends[sessionID]?.last?.sendID == stopped {
                liveEvents[sessionID] = nil
                liveEventActivity[sessionID] = nil
                liveEventRevisions[sessionID, default: 0] += 1
            }
        } catch {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "error", error: error.localizedDescription)
            if sends[sessionID]?.last?.sendID == stopped {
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
        sends = [:]
        payloads = [:]
        sentIdentities = [:]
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

    private func send(_ sendID: UUID, in sessionID: String) -> LiveTurn? {
        sends[sessionID]?.first { $0.sendID == sendID }
    }

    private func update(_ turn: LiveTurn, _ change: (inout LiveTurn) -> Void) {
        update(turn.sendID, in: turn.sessionID, change)
    }

    /// Changes a send still on screen; one that has left stays gone.
    private func update(_ sendID: UUID, in sessionID: String, _ change: (inout LiveTurn) -> Void) {
        guard var tracked = sends[sessionID],
              let index = tracked.firstIndex(where: { $0.sendID == sendID })
        else { return }
        change(&tracked[index])
        sends[sessionID] = tracked
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    /// Changes the turn this device is streaming.
    private func updateLiveTurn(_ sessionID: String, _ change: (inout LiveTurn) -> Void) {
        guard let sendID = sends[sessionID]?.last?.sendID else { return }
        update(sendID, in: sessionID, change)
    }

    private func remove(_ turn: LiveTurn) {
        sends[turn.sessionID]?.removeAll { $0.sendID == turn.sendID }
        if sends[turn.sessionID]?.isEmpty == true {
            sends[turn.sessionID] = nil
        }
        payloads[turn.sendID] = nil
        liveTurnRevisions[turn.sessionID, default: 0] += 1
    }

    private func track(
        sessionID: String,
        user: String,
        payload: SendPayload,
        hidden: Bool = false
    ) -> LiveTurn {
        let persistedThroughSequence = sessionStore.details[sessionID]?.messages.map(\.seq).max() ?? 0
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
            persistedThroughSequence: persistedThroughSequence,
            attachments: payload.attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, mimeType: $0.mimeType, size: $0.size, uploading: true)
            },
            transcriptMatch: transcriptMatch,
            hidden: hidden
        )
        payloads[turn.sendID] = payload
        sends[sessionID, default: []].append(turn)
        liveTurnRevisions[sessionID, default: 0] += 1
        return turn
    }

    /// Lets go of each send whose request is over and whose copy the
    /// thread's stored messages now hold. The stored message is on screen in
    /// its place by then, so nothing is ever between the two.
    private func settle(_ sessionID: String) {
        guard let tracked = sends[sessionID], !tracked.isEmpty else { return }
        let messages = sessionStore.details[sessionID]?.messages ?? []
        let copies = tracked.storedCopies(in: messages)
        var remaining: [LiveTurn] = []
        var settledThrough = 0
        for turn in tracked {
            guard turn.ended, let index = copies[turn.sendID] else {
                remaining.append(turn)
                continue
            }
            let sequence = messages[index].seq
            sentIdentities[sessionID, default: [:]][sequence] = turn.sendID
            settledThrough = max(settledThrough, sequence)
            payloads[turn.sendID] = nil
        }
        guard remaining.count != tracked.count else { return }
        // A copy now spoken for cannot also be a later send's of the same words.
        for index in remaining.indices where copies[remaining[index].sendID] == nil {
            remaining[index].persistedThroughSequence = max(remaining[index].persistedThroughSequence, settledThrough)
        }
        sends[sessionID] = remaining.isEmpty ? nil : remaining
        liveTurnRevisions[sessionID, default: 0] += 1
    }

    private func handleSessionEvent(_ event: SessionEvent, sessionID: String) async {
        notifySessionEventError(event, sessionID: sessionID)

        if event.type == "session" {
            refreshRecord(sessionID)
            // Jaz Cloud reports a message it recorded this way. One sent from
            // here and waiting on its copy loads the thread to find it.
            if connection.isCloud, sends[sessionID]?.contains(where: { $0.ended && $0.delivery == .accepted }) == true {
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
        if sends[sessionID]?.last?.sendID == turn.sendID {
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveEventRevisions[sessionID, default: 0] += 1
        }
        update(turn) {
            $0.ended = true
            $0.settleAttachments()
            if let failure, $0.delivery == .sending {
                $0.delivery = .failed(failure)
            }
        }
        settle(sessionID)
        if let failure, send(turn.sendID, in: sessionID) != nil {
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
        let task = Task { @MainActor [weak self, sessionStore] in
            repeat {
                if self?.reconciliationTasks[sessionID]?.token == token {
                    self?.reconciliationTasks[sessionID]?.stale = false
                }
                await sessionStore.loadThread(id: sessionID, force: true)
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
