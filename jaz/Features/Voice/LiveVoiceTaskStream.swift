import Foundation

/// Follows delegated agent work via SSE and snapshot refreshes, feeding
/// incremental replies and status updates back into the active voice provider.
@MainActor
final class LiveVoiceTaskStream {
    private enum ReplayState {
        case preparing, following, stopped
    }

    private let readSnapshot: (_ initial: Bool) async throws -> LiveVoiceContext.Snapshot
    private let subscribeEvents: (_ afterSeq: Int, _ onEvent: @escaping @MainActor (LiveVoiceContext.EventInfo) -> Void, _ onConnection: @escaping @MainActor (Bool) -> Void) -> () -> Void
    private let callID: String
    private let appendContext: (_ text: String, _ speak: Bool, _ delegationID: String?, _ sourceSeq: Int?) -> Void
    private let onState: (_ activity: String?, _ error: String) -> Void

    private var snapshot: LiveVoiceContext.Snapshot?
    private var tasks: [LiveVoiceTask] = []
    private var completedTask: LiveVoiceTask?
    private var stopEvents: (() -> Void)?
    private var initialRead: Task<(text: String, botName: String?), Error>?
    private var state: ReplayState = .preparing
    private var readingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var outputTimer: Task<Void, Never>?
    private var dirty = false
    private var lastContext = ""
    private var lastTools = ""
    private var lastActivity: String?
    private var lastError = ""
    private var hasPublished = false

    init(
        callID: String,
        readSnapshot: @escaping (_ initial: Bool) async throws -> LiveVoiceContext.Snapshot,
        subscribeEvents: @escaping (_ afterSeq: Int, _ onEvent: @escaping @MainActor (LiveVoiceContext.EventInfo) -> Void, _ onConnection: @escaping @MainActor (Bool) -> Void) -> () -> Void,
        appendContext: @escaping (_ text: String, _ speak: Bool, _ delegationID: String?, _ sourceSeq: Int?) -> Void,
        onState: @escaping (_ activity: String?, _ error: String) -> Void
    ) {
        self.callID = callID
        self.readSnapshot = readSnapshot
        self.subscribeEvents = subscribeEvents
        self.appendContext = appendContext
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
            return (text: lastContext, botName: botName)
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
        stopEvents = subscribeEvents(
            snapshot.latestEventSeq,
            { [weak self] event in
                self?.handleStreamEvent(event)
            },
            { [weak self] connected in
                guard let self, state == .following else { return }
                if connected {
                    refresh()
                } else {
                    publish(error: "Reconnecting to agent updates…")
                }
            }
        )
    }

    func follow(_ task: LiveVoiceTask) {
        completedTask = nil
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
        guard state == .following, var current = snapshot,
              event.sessionID == current.session.id,
              event.acpID == nil || event.acpID == "" || event.acpID == event.sessionID
        else { return }

        if event.type == "session" || event.type == "assistant" {
            refresh()
            return
        }
        guard event.type.hasPrefix("acp") || event.roomText != nil || event.permission != nil else { return }

        apply(&current, event: event)
        snapshot = current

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
                    appendContext("Current chat identity: the user renamed you to \(encoded). This is now your own name.", false, nil, nil)
                }
                if let previous = snapshot {
                    for event in previous.events.sorted(by: { $0.seq < $1.seq }) where event.seq > next.latestEventSeq {
                        var replacement = event
                        replacement.projectionOp = "replace"
                        apply(&next, event: replacement)
                    }
                    snapshot = next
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
        lastContext = LiveVoiceContext.chatContext(for: loaded)
        lastTools = LiveVoiceContext.toolContext(for: loaded)
    }

    private func apply(_ snapshot: inout LiveVoiceContext.Snapshot, event: LiveVoiceContext.EventInfo) {
        if event.seq != 0 && event.seq <= snapshot.latestEventSeq {
            return
        }
        snapshot.events = LiveVoiceContext.mergeSessionEvent(snapshot.events, event)
        snapshot.latestEventSeq = max(snapshot.latestEventSeq, event.seq)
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
        let tools = LiveVoiceContext.toolContext(for: snapshot)
        if tools != lastTools {
            appendContext(tools, false, nil, nil)
            lastTools = tools
        }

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
            if !finished || update.state == "completed" {
                for chunk in LiveVoiceContext.replyChunks(for: &task, in: snapshot) {
                    appendContext(chunk.text, true, task.delegationID, chunk.seq)
                }
            }
            let progress = "\(update.state):\(update.text)"
            if progress != task.progress {
                task.progress = progress
                let hasOutput = !task.output.isEmpty
                let speak = update.state == "approval"
                    || update.state == "failed"
                    || update.state == "cancelled"
                    || (update.state == "waiting" && !hasOutput)
                    || (update.state == "completed" && !hasOutput)
                let text = (update.state == "completed" && hasOutput)
                    ? "Agent work completed."
                    : "Agent task \(update.state): \(String(update.text.prefix(12_000)))"
                appendContext(text, speak, task.delegationID, nil)
            }
            if finished {
                if update.state == "completed" {
                    completedTask = task
                }
            } else {
                remaining.append(task)
            }
        }
        tasks = remaining

        if tasks.isEmpty, snapshot.session.sourceType == "bot", var completed = completedTask {
            for chunk in LiveVoiceContext.replyChunks(for: &completed, in: snapshot) {
                appendContext(chunk.text, true, completed.delegationID, chunk.seq)
            }
            completedTask = completed
        }

        publish()

        if tasks.isEmpty && !LiveVoiceContext.agentRunning(in: snapshot) {
            let context = LiveVoiceContext.chatContext(for: snapshot, activeCallID: callID)
            if context != lastContext {
                appendContext(context, false, nil, nil)
                lastContext = context
            }
        }
    }

    private func publish(error: String = "") {
        let activity: String?
        if let latest = tasks.last, let snapshot {
            activity = LiveVoiceContext.taskActivity(for: latest, in: snapshot)
        } else {
            activity = nil
        }
        if !hasPublished || activity != lastActivity || error != lastError {
            hasPublished = true
            lastActivity = activity
            lastError = error
            onState(activity, error)
        }
    }
}
