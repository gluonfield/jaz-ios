import Foundation
import Observation

private let eventReconnectInitialDelay = 1.0
private let eventReconnectMaxDelay = 15.0

private enum EventCheckpointError: Error {
    case snapshotUnavailable
}

private struct TrackedTask {
    var token: UUID
    var task: Task<Void, Never>
}

private enum Refresh: Hashable {
    case record(String)
    case transcript(String)
}

private struct RefreshTask {
    let task: Task<Void, Never>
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
        // A retry keeps the request ID. Its predecessor may still be unwinding.
        let attempt: UUID
        let task: Task<String?, Never>
        let route: TurnRoute
        var submitting = true
    }

    private var eventSubscriptions: [String: TrackedTask] = [:]
    private var activeSends: [String: [ActiveSend]] = [:]
    private var refreshes: [Refresh: RefreshTask] = [:]

    private(set) var liveEvents: [String: [SessionEvent]] = [:]
    private(set) var liveEventActivity: [String: ParsedTimestamp] = [:]
    private(set) var swarmRevisions: [String: Int] = [:]
    private(set) var liveEventRevisions: [String: Int] = [:]
    private(set) var cancellingSessionIDs: Set<String> = []

    init(connection: ConnectionStore, sessionStore: SessionStore, toastStore: ToastStore) {
        self.connection = connection
        self.sessionStore = sessionStore
        self.toastStore = toastStore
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
        sessionStore.outbox.turns(in: sessionID)
    }

    /// The send each of the thread's stored messages came from, by message
    /// sequence, so a chat can keep drawing the message as the row it sent.
    func sentIdentities(for sessionID: String) -> [Int: UUID] {
        sessionStore.outbox.identities[sessionID] ?? [:]
    }

    func events(for sessionID: String) -> [SessionEvent] {
        liveEvents[sessionID] ?? []
    }

    func liveToolIDs(for sessionID: String) -> Set<String> {
        Set(events(for: sessionID).flatMap { $0.acp?.toolCalls ?? [] }.map(\.id))
    }

    func latestEventActivity(for sessionID: String) -> ParsedTimestamp? {
        liveEventActivity[sessionID]
    }

    func liveEventRevision(for sessionID: String) -> Int {
        liveEventRevisions[sessionID] ?? 0
    }

    func isStreaming(sessionID: String) -> Bool {
        activeSends[sessionID]?.contains { $0.submitting && $0.route.isDirect } == true
    }

    func isCancelling(sessionID: String) -> Bool {
        cancellingSessionIDs.contains(sessionID)
    }

    func openThread(_ sessionID: String) async {
        if let cursor = sessionStore.restoreCheckpointedThread(id: sessionID) {
            subscribeEvents(for: sessionID, afterSeq: cursor)
            return
        }
        let hasOutbox = sessionStore.details[sessionID]?.outbox?.isEmpty == false
        await sessionStore.loadThread(id: sessionID, force: hasOutbox)
        subscribeEvents(for: sessionID, afterSeq: sessionStore.details[sessionID]?.replayCursor)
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
                        if checkpointed, let seq = event.seq, seq > 0 {
                            guard seq > (lastSeenSeq ?? 0) else { continue }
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
                if !checkpointed { await self?.refresh(.transcript(sessionID)).value }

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
        reply: MessageReply? = nil,
        route: TurnRoute = .steer
    ) -> Task<String?, Never> {
        let trimmed = text.trimmed
        guard connection.canWriteWorkspace else {
            return Task { ConnectionStore.viewerReadOnlyMessage }
        }
        guard !trimmed.isEmpty || !attachments.isEmpty else { return Task { nil } }
        guard let repository = connection.repository else { return Task { APIError.missingRepository.localizedDescription } }
        let route = sessionStore.queueSession(sessionID)?.isBotChat == true ? .steer : route
        // Photos show from the phone while they upload.
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        let turn = LiveTurn(
            sessionID: sessionID,
            user: trimmed,
            actorUserID: connection.cloudProfile?.userID,
            reply: reply,
            persistedThroughSequence: sessionStore.details[sessionID]?.messages.map(\.seq).max() ?? 0,
            attachments: attachments.map { LiveAttachment($0, uploading: true) },
            transcriptMatch: .textAndAttachments,
            isShown: route.isDirect
        )
        sessionStore.outbox.add(turn, payload: SendPayload(attachments: attachments, planRequested: planRequested, route: route))
        return submit(turn, route: route, repository: repository)
    }

    /// Sends again a message the server never took. It goes where a message
    /// sent now would: to the end of the chat.
    func retry(sessionID: String, sendID: UUID) {
        guard connection.canWriteWorkspace,
              let repository = connection.repository,
              let (turn, payload) = sessionStore.outbox.restart(sendID, in: sessionID)
        else { return }
        submit(turn, route: payload.route, repository: repository)
    }

    /// Deletes a message the server never took.
    func discard(sessionID: String, sendID: UUID) {
        guard let turn = sessionStore.outbox.turn(sendID, in: sessionID), case .failed = turn.delivery else { return }
        sessionStore.outbox.remove(turn.sendID, in: sessionID)
    }

    func changeDelivery(_ action: OutboxAction, sessionID: String, requestID: String) async {
        guard connection.canWriteWorkspace, let repository = connection.repository else { return }
        do {
            try await repository.changeDelivery(action, sessionID: sessionID, requestID: requestID)
        } catch {
            guard connection.repository === repository else { return }
            toastStore.show(error.localizedDescription, style: .danger)
        }
        if connection.repository === repository {
            await refresh(.transcript(sessionID)).value
        }
    }

    /// Serialize admissions, allowing transcript reloads to overlap.
    @discardableResult
    private func submit(_ turn: LiveTurn, route: TurnRoute, repository: any SessionRepository) -> Task<String?, Never> {
        let sessionID = turn.sessionID
        let attempt = UUID()
        if route.isDirect {
            sessionStore.updateSessionStatus(sessionID: sessionID, status: "running")
        }
        let task = Task { [weak self] in
            await self?.waitForEarlierSends(in: sessionID, before: attempt)
            let failure = await self?.deliver(turn, repository: repository)
            return await self?.finishSend(turn, attempt: attempt, failure: failure)
        }
        activeSends[sessionID, default: []].append(ActiveSend(
            id: turn.sendID, attempt: attempt, task: task, route: route
        ))
        return task
    }

    /// Keep POSTs in tap order. A receipt from either the request or a
    /// snapshot releases the next send. A failed request also releases it
    /// immediately, while we check history for a lost acknowledgement.
    private func waitForEarlierSends(in sessionID: String, before attempt: UUID) async {
        let pending = Observations {
            for send in self.activeSends[sessionID] ?? [] {
                if send.attempt == attempt { break }
                if send.submitting && self.sessionStore.outbox.turn(send.id, in: sessionID)?.delivery == .sending {
                    return true
                }
            }
            return false
        }
        for await waiting in pending {
            if !waiting { return }
        }
    }

    private func deliver(_ turn: LiveTurn, repository: any SessionRepository) async -> String? {
        let sessionID = turn.sessionID
        do {
            try Task.checkCancellation()
            guard let payload = sessionStore.outbox.payloadToSend(turn) else { return nil }
            let uploaded: [Attachment]
            if let arrived = payload.uploaded {
                uploaded = arrived
            } else {
                uploaded = try await sessionStore.uploads.uploaded(payload.attachments, sessionID: sessionID) { index, attachment in
                    update(turn) {
                        $0.attachments[index] = LiveAttachment(attachment, replacing: $0.attachments[index])
                    }
                }
                sessionStore.outbox.setUploaded(uploaded, for: turn.sendID, in: sessionID)
            }
            try Task.checkCancellation()
            let request = SubmitTurn(
                text: turn.user,
                attachments: uploaded,
                planRequested: payload.planRequested,
                clientRequestID: turn.sendID.uuidString,
                reply: turn.reply,
                route: payload.route
            )
            let waiting = try await sessionStore.admitTurn(
                sessionID: sessionID, request: request, repository: repository
            ) {
                guard !Task.isCancelled, connection.repository === repository else { return }
                update(turn) { $0.accept() }
            }
            if waiting, !payload.route.isDirect {
                sessionStore.outbox.remove(turn.sendID, in: sessionID)
            }
            return nil
        } catch is CancellationError {
            return Self.stoppedBeforeSending
        } catch {
            return error.localizedDescription
        }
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
        await refresh(.transcript(sessionID)).value
    }

    func answer(sessionID: String, request: InteractiveResponseRequest) async throws {
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        try await repository.answerInteractive(sessionID: sessionID, request: request)
        await refresh(.transcript(sessionID)).value
    }

    func cancel(sessionID: String) async {
        guard connection.canWriteWorkspace else { return }
        guard !cancellingSessionIDs.contains(sessionID) else { return }
        cancellingSessionIDs.insert(sessionID)
        defer { cancellingSessionIDs.remove(sessionID) }
        // A message sent while the stop is under way keeps its own turn.
        let stopped = sessionStore.outbox.turns(in: sessionID).last

        if let active = activeSends.removeValue(forKey: sessionID) {
            for send in active {
                send.task.cancel()
            }
            // A stopped send is over. One the server had not taken stays,
            // not sent, for the person to send again or delete.
            for send in active {
                sessionStore.endSend(send.id, in: sessionID, failure: Self.stoppedBeforeSending)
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
        await refresh(.transcript(sessionID)).value
    }

    func clear() {
        for sends in activeSends.values {
            for send in sends {
                send.task.cancel()
            }
        }
        activeSends = [:]
        for refresh in refreshes.values {
            refresh.task.cancel()
        }
        refreshes = [:]
        sessionStore.outbox = SentMessageOutbox()
        liveEvents = [:]
        liveEventActivity = [:]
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
        sessionStore.outbox.turns(in: turn.sessionID).last?.sendID == turn.sendID
    }

    private func update(_ turn: LiveTurn, _ change: (inout LiveTurn) -> Void) {
        sessionStore.outbox.update(turn.sendID, in: turn.sessionID, change)
    }

    /// Changes the turn this device is streaming.
    private func updateLiveTurn(_ sessionID: String, _ change: (inout LiveTurn) -> Void) {
        guard let sendID = sessionStore.outbox.turns(in: sessionID).last?.sendID else { return }
        sessionStore.outbox.update(sendID, in: sessionID, change)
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
            refresh(.record(sessionID))
            return
        }
        if event.type == "session" {
            refresh(.record(sessionID))
            // The thread reports a message it recorded this way. One sent from
            // here and waiting on its copy loads the thread to find it.
            if sessionStore.outbox.turns(in: sessionID).contains(where: { $0.ended && $0.delivery == .accepted }) {
                refresh(.transcript(sessionID))
            }
            return
        }

        if event.type == "assistant" {
            // Local announces stored user messages with an unnumbered
            // assistant event, including while the POST is still in flight.
            await refresh(.transcript(sessionID)).value
            if !isStreaming(sessionID: sessionID) {
                liveEvents[sessionID] = nil
                liveEventActivity[sessionID] = nil
                liveEventRevisions[sessionID, default: 0] += 1
            }
            return
        }
        // Keep numbered text deltas intact until they meet persisted history.
        // Combining them here would lose the sequence of an overlapping prefix.
        if event.durableSequence != nil, event.type == "acp_message" || event.type == "acp_thought" {
            liveEvents[sessionID, default: []].append(event)
        } else {
            liveEvents[sessionID] = SessionEventLogic.merge(liveEvents[sessionID] ?? [], with: event)
        }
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
            await refresh(.transcript(sessionID)).value
        }

        if Self.isTerminal(event) {
            await refresh(.transcript(sessionID)).value
            liveEvents[sessionID] = nil
            liveEventActivity[sessionID] = nil
            liveEventRevisions[sessionID, default: 0] += 1
        }
    }

    private func setLiveError(_ message: String, sessionID: String) {
        let text = message.trimmed.isEmpty ? "Something went wrong." : message.trimmed
        updateLiveTurn(sessionID) { $0.responseError = text }
        notifyCriticalError(text, sessionID: sessionID, context: "Stream")
    }

    /// Ends a send. `failure` says why the server never took the message.
    /// Its message stays on screen either way: taken, until the thread's
    /// stored messages hold its copy; not taken, until the person sends it
    /// again or deletes it.
    private func finishSend(_ turn: LiveTurn, attempt: UUID, failure: String?) async -> String? {
        let sessionID = turn.sessionID
        guard let index = activeSends[sessionID]?.firstIndex(where: { $0.attempt == attempt }) else { return failure }
        activeSends[sessionID]?[index].submitting = false
        defer {
            activeSends[sessionID]?.removeAll { $0.attempt == attempt }
            if activeSends[sessionID]?.isEmpty == true { activeSends[sessionID] = nil }
        }
        guard sessionStore.outbox.turn(turn.sendID, in: sessionID) != nil else { return nil }
        await refresh(.transcript(sessionID)).value
        // The message's rise from the composer finishes before its stored
        // copy takes its place.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: turn.at))
        guard activeSends[sessionID]?.contains(where: { $0.attempt == attempt }) == true else { return failure }
        sessionStore.endSend(turn.sendID, in: sessionID, failure: failure)
        guard case let .failed(reason) = sessionStore.outbox.turn(turn.sendID, in: sessionID)?.delivery else { return nil }
        notifyCriticalError(reason, sessionID: sessionID, context: "Stream")
        return reason
    }

    /// A request during a read needs a fresh snapshot. Coalesce those
    /// requests into one further read, separately for each thread's record
    /// (usage, queue, status) and transcript. Both update the list entry.
    @discardableResult
    private func refresh(_ target: Refresh) -> Task<Void, Never> {
        if let running = refreshes[target] {
            refreshes[target]?.stale = true
            return running.task
        }
        let checkpointed = connection.supportsSSECheckpoint
        let task = Task { @MainActor [weak self, sessionStore] in
            repeat {
                guard !Task.isCancelled else { return }
                self?.refreshes[target]?.stale = false
                switch target {
                case let .record(id):
                    await sessionStore.refreshSession(id: id)
                case let .transcript(id):
                    // A latest-page read can skip a Cloud replay backlog.
                    await sessionStore.loadThread(id: id, force: !checkpointed)
                }
            } while self?.refreshes[target]?.stale == true
            guard !Task.isCancelled else { return }
            self?.refreshes[target] = nil
        }
        refreshes[target] = RefreshTask(task: task)
        return task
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
