import Foundation

/// Follows delegated agent work via SSE and snapshot refreshes, routing
/// substantive results and live permissions through the Line Arbiter.
/// Never pushes idle `chatContext` diffs or raw tool-call churn onto the line.
@MainActor
final class LiveVoiceTaskStream {
    private enum ReplayState {
        case preparing, following, stopped
    }

    private let readSnapshot: (_ initial: Bool) async throws -> LiveVoiceContext.Snapshot
    private let subscribeEvents: (_ afterSeq: Int, _ onEvent: @escaping @MainActor (LiveVoiceContext.EventInfo) -> Void, _ onConnection: @escaping @MainActor (Bool) -> Void) -> () -> Void
    private let callID: String
    private let emitItem: (LiveVoiceArbiter.Item) -> Void
    private let onState: (_ activity: String?, _ error: String, _ reconnecting: Bool) -> Void

    private var snapshot: LiveVoiceContext.Snapshot?
    private var tasks: [LiveVoiceTask] = []
    private var stopEvents: (() -> Void)?
    private var initialRead: Task<(text: String, botName: String?), Error>?
    private var state: ReplayState = .preparing
    private var readingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var outputTimer: Task<Void, Never>?
    private var dirty = false
    private var hasDisconnected = false
    private var lastEventSeq = 0
    private var initialContext = ""
    private var lastActivity: String?
    private var lastError = ""
    private var lastReconnecting = false
    private var hasPublished = false

    init(
        callID: String,
        readSnapshot: @escaping (_ initial: Bool) async throws -> LiveVoiceContext.Snapshot,
        subscribeEvents: @escaping (_ afterSeq: Int, _ onEvent: @escaping @MainActor (LiveVoiceContext.EventInfo) -> Void, _ onConnection: @escaping @MainActor (Bool) -> Void) -> () -> Void,
        emitItem: @escaping (LiveVoiceArbiter.Item) -> Void,
        onState: @escaping (_ activity: String?, _ error: String, _ reconnecting: Bool) -> Void
    ) {
        self.callID = callID
        self.readSnapshot = readSnapshot
        self.subscribeEvents = subscribeEvents
        self.emitItem = emitItem
        self.onState = onState
    }

    func loadInitialContext() -> Task<(text: String, botName: String?), Error> {
        let task = Task { @MainActor in
            defer {
                initialRead = nil
                beginReplay()
            }
            let loaded = try await readSnapshot(true)
            try Task.checkCancellation()
            seedSnapshot(loaded)
            let botName = loaded.session.sourceType == "bot" ? (loaded.session.title.nilIfEmpty ?? "Jaz") : nil
            return (text: initialContext, botName: botName)
        }
        initialRead = task
        return task
    }

    func start() {
        guard state == .preparing else { return }
        state = .following
        beginReplay()
    }

    private func beginReplay() {
        guard state == .following, initialRead == nil, stopEvents == nil else { return }
        guard let snapshot else {
            refresh()
            return
        }
        let cursor = max(lastEventSeq, snapshot.latestEventSeq)
        lastEventSeq = cursor
        stopEvents = subscribeEvents(
            cursor,
            { [weak self] event in
                self?.handleStreamEvent(event)
            },
            { [weak self] connected in
                guard let self, state == .following else { return }
                if connected {
                    let wasDisconnected = hasDisconnected
                    hasDisconnected = false
                    publish(error: "")
                    if wasDisconnected || !tasks.isEmpty {
                        refresh()
                    }
                } else {
                    hasDisconnected = true
                    publish(error: "Reconnecting to agent updates…")
                }
            }
        )
    }

    func follow(_ task: LiveVoiceTask) {
        tasks.append(task)
        publish()
        refresh()
    }

    func unansweredQuestion() -> LiveVoiceQuestion? {
        snapshot.flatMap { LiveVoiceContext.unansweredQuestion(in: $0) }
    }

    func stop() {
        state = .stopped
        initialRead?.cancel()
        initialRead = nil
        stopEvents?()
        stopEvents = nil
        readingTask?.cancel()
        readingTask = nil
        retryTask?.cancel()
        retryTask = nil
        outputTimer?.cancel()
        outputTimer = nil
    }

    // MARK: - Event handling

    private func handleStreamEvent(_ event: LiveVoiceContext.EventInfo) {
        if event.seq > lastEventSeq {
            lastEventSeq = event.seq
        }
        guard state == .following, var current = snapshot,
              event.sessionID == current.session.id,
              event.acpID == nil || event.acpID == "" || event.acpID == event.sessionID
        else { return }

        if event.type == "session" || event.type == "assistant" || event.type == "user_message" {
            if !tasks.isEmpty {
                refresh()
            }
            return
        }
        if event.roomSpeaker == "user", tasks.contains(where: { $0.userMessageSeq == nil }) {
            refresh()
        }
        guard event.type.hasPrefix("acp") || event.roomText != nil || event.permission != nil else { return }

        apply(&current, event: event)
        snapshot = current

        guard !tasks.isEmpty else {
            publish()
            return
        }
        if event.type == "acp_message" {
            publish()
            if outputTimer == nil {
                outputTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, !Task.isCancelled, state == .following else { return }
                    outputTimer = nil
                    deliver(onlyWithUserMessage: true)
                }
            }
        } else {
            deliver(onlyWithUserMessage: true)
        }
    }

    private func refresh() {
        dirty = true
        guard state == .following, initialRead == nil, readingTask == nil else { return }
        readingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { readingTask = nil }
            await drainRefresh()
        }
    }

    private func drainRefresh() async {
        while dirty && state == .following {
            dirty = false
            retryTask?.cancel()
            retryTask = nil
            let trackedIDs = Set(tasks.map(\.id))
            do {
                var next = try await readSnapshot(snapshot == nil)
                guard state == .following else { return }
                if let previous = snapshot,
                   previous.session.sourceType == "bot",
                   next.session.title != previous.session.title {
                    let encoded = (try? String(data: JSONEncoder().encode(next.session.title), encoding: .utf8)) ?? "\"\(next.session.title)\""
                    emitItem(LiveVoiceArbiter.Item(
                        kind: .commentary,
                        key: "identity",
                        text: "Current chat identity: the user renamed you to \(encoded). This is now your own name.",
                        speak: false,
                        delegationID: nil,
                        sourceSeq: nil
                    ))
                }
                if let previous = snapshot {
                    for event in previous.events.sorted(by: { $0.seq < $1.seq }) where event.seq > next.latestEventSeq {
                        var replacement = event
                        replacement.projectionOp = "replace"
                        apply(&next, event: replacement)
                    }
                    snapshot = next
                    lastEventSeq = max(lastEventSeq, next.latestEventSeq)
                } else {
                    seedSnapshot(next)
                }
                beginReplay()
                deliver(onlyWithUserMessage: false, matchingIDs: trackedIDs)
            } catch {
                guard state == .following else { return }
                publish(error: "Couldn't follow agent work: \(error.localizedDescription)")
                retryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled, state == .following else { return }
                    refresh()
                }
            }
        }
    }

    private func seedSnapshot(_ loaded: LiveVoiceContext.Snapshot) {
        snapshot = loaded
        lastEventSeq = max(lastEventSeq, loaded.latestEventSeq)
        initialContext = LiveVoiceContext.chatContext(for: loaded, activeCallID: callID)
    }

    private func apply(_ snapshot: inout LiveVoiceContext.Snapshot, event: LiveVoiceContext.EventInfo) {
        if event.seq != 0 && event.seq <= snapshot.latestEventSeq {
            return
        }
        snapshot.events = LiveVoiceContext.mergeSessionEvent(snapshot.events, event)
        snapshot.latestEventSeq = max(snapshot.latestEventSeq, event.seq)
        lastEventSeq = max(lastEventSeq, snapshot.latestEventSeq)
        if let state = event.acpState {
            snapshot.acpState = state
        }
        if let permissions = event.acpPermissions {
            snapshot.acpPermissions = permissions
        }
        if let permission = event.permission {
            snapshot.acpPermissions.removeAll { $0.id == permission.id }
            if permission.status == "pending" {
                snapshot.acpPermissions.append(permission)
            }
        }
    }

    private func deliver(onlyWithUserMessage: Bool, matchingIDs: Set<String>? = nil) {
        guard let snapshot else { return }
        let isBot = snapshot.session.sourceType == "bot"

        var remaining: [LiveVoiceTask] = []
        for var task in tasks {
            let eligible = (!onlyWithUserMessage || task.userMessageSeq != nil)
                && (matchingIDs == nil || matchingIDs?.contains(task.id) == true)
            guard eligible else {
                remaining.append(task)
                continue
            }
            let update = LiveVoiceContext.taskUpdate(for: &task, in: snapshot)
            let finished = update.isFinished

            // Suppress interim bot room_message acknowledgements while the task
            // is still running; on completion deliver only the final substantive reply.
            let shouldDeliverReplies = finished
                ? update.state == "completed"
                : !isBot
            if shouldDeliverReplies {
                let rawChunks = LiveVoiceContext.replyChunks(for: &task, in: snapshot)
                let chunks = (isBot && finished) ? Array(rawChunks.suffix(1)) : rawChunks
                for chunk in chunks {
                    emitItem(LiveVoiceArbiter.Item(
                        kind: .taskResult,
                        key: "task:\(task.id)",
                        text: chunk.text,
                        speak: true,
                        delegationID: task.delegationID,
                        sourceSeq: chunk.seq,
                        appendOnFold: true
                    ))
                }
                if finished,
                   update.state == "completed",
                   !isBot,
                   let tail = LiveVoiceContext.completedReplyTail(for: &task, in: snapshot) {
                    emitItem(LiveVoiceArbiter.Item(
                        kind: .taskResult,
                        key: "task:\(task.id)",
                        text: tail.text,
                        speak: true,
                        delegationID: task.delegationID,
                        sourceSeq: tail.seq,
                        appendOnFold: true
                    ))
                }
            }

            let progress = "\(update.state):\(update.text)"
            if progress != task.progress {
                task.progress = progress
                let hasOutput = !task.output.isEmpty
                switch update.state {
                case "approval", "waiting":
                    if update.state == "approval" || !hasOutput {
                        emitItem(LiveVoiceArbiter.Item(
                            kind: .permission,
                            key: "perm:\(task.id)",
                            text: "Agent task \(update.state): \(String(update.text.prefix(12_000)))",
                            speak: true,
                            delegationID: task.delegationID,
                            sourceSeq: nil
                        ))
                    }
                case "failed", "cancelled":
                    emitItem(LiveVoiceArbiter.Item(
                        kind: .taskResult,
                        key: "task:\(task.id)",
                        text: "Agent task \(update.state): \(String(update.text.prefix(12_000)))",
                        speak: true,
                        delegationID: task.delegationID,
                        sourceSeq: nil
                    ))
                case "completed":
                    if !hasOutput {
                        emitItem(LiveVoiceArbiter.Item(
                            kind: .taskResult,
                            key: "task:\(task.id)",
                            text: "Agent task completed: \(String(update.text.prefix(12_000)))",
                            speak: true,
                            delegationID: task.delegationID,
                            sourceSeq: nil
                        ))
                    }
                default:
                    // Suppress redundant "running" and "superseded" mid-call chatter.
                    break
                }
            }
            if !finished {
                remaining.append(task)
            }
        }
        tasks = remaining
        publish()
    }

    private func publish(error: String = "") {
        let activity: String?
        if let latest = tasks.last, let snapshot {
            activity = LiveVoiceContext.taskActivity(for: latest, in: snapshot)
        } else {
            activity = nil
        }
        let reconnecting = hasDisconnected
        if !hasPublished || activity != lastActivity || error != lastError || reconnecting != lastReconnecting {
            hasPublished = true
            lastActivity = activity
            lastError = error
            lastReconnecting = reconnecting
            onState(activity, error, reconnecting)
        }
    }
}
