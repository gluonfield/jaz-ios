import Foundation

/// 4-state client Line Arbiter (`dead | callers | busy | free`) modeled on
/// Grok Bot's `$N` arbiter. Owns every outbound context/result injection onto
/// the live voice channel so updates never talk over the caller, fold stale
/// churn while busy, drop non-result commentary on barge-in, and reject
/// hallucinated cold-start delegations before the caller has spoken.
@MainActor
final class LiveVoiceArbiter {
    enum LineState: String, Equatable, Sendable {
        case dead
        case callers
        case busy
        case free
    }

    enum ItemKind: Equatable, Sendable {
        case commentary
        case taskResult
        case permission

        var survivesInterruption: Bool {
            switch self {
            case .commentary: false
            case .taskResult, .permission: true
            }
        }

        var priority: Int {
            switch self {
            case .commentary: 0
            case .taskResult: 1
            case .permission: 2
            }
        }
    }

    struct Item: Equatable, Sendable {
        var kind: ItemKind
        var key: String
        var text: String
        var speak: Bool
        var delegationID: String?
        var sourceSeq: Int?
        var appendOnFold: Bool = false
    }

    private(set) var lineState: LineState = .dead
    private(set) var owed: [Item] = []
    private(set) var userTurnCount = 0

    var hasCallerSpoken: Bool { userTurnCount > 0 }

    private let settleDelay: Duration
    private let callerSilenceTimeout: Duration?
    private let assistantSilenceTimeout: Duration?
    private let deliver: (Item) -> Void
    private var alive = false
    private var userSpeaking = false
    private var assistantSpeaking = false
    private var activeUserTurnID: String?
    private var activeAssistantTurnID: String?
    private var settleTask: Task<Void, Never>?
    private var callerSilenceTask: Task<Void, Never>?
    private var assistantSilenceTask: Task<Void, Never>?

    init(
        settleDelay: Duration = .milliseconds(250),
        callerSilenceTimeout: Duration? = .milliseconds(1_500),
        assistantSilenceTimeout: Duration? = .seconds(5),
        deliver: @escaping (Item) -> Void
    ) {
        self.settleDelay = settleDelay
        self.callerSilenceTimeout = callerSilenceTimeout
        self.assistantSilenceTimeout = assistantSilenceTimeout
        self.deliver = deliver
    }

    func providerReady() {
        guard !alive else { return }
        alive = true
        recomputeState(scheduleSettle: true)
    }

    func transportClosed() {
        alive = false
        userSpeaking = false
        assistantSpeaking = false
        activeUserTurnID = nil
        activeAssistantTurnID = nil
        cancelSettle()
        cancelCallerSilence()
        cancelAssistantSilence()
        owed.removeAll()
        lineState = .dead
    }

    func noteCallerSpeech() {
        if userTurnCount == 0 {
            userTurnCount = 1
        }
        if userSpeaking {
            scheduleCallerSilence()
        }
    }

    func noteAssistantSpeech() {
        if assistantSpeaking {
            scheduleAssistantSilence()
        }
    }

    func canAdmitDelegation(providerDelegation: Bool) -> Bool {
        !providerDelegation || hasCallerSpoken
    }

    func userTurnStarted(turnID: String? = nil) {
        userTurnCount += 1
        let wasUserSpeaking = userSpeaking
        activeUserTurnID = turnID
        userSpeaking = true
        if !wasUserSpeaking {
            // Barge-in supersedes any in-flight assistant turn under interruption policy.
            cancelAssistantSilence()
            assistantSpeaking = false
            activeAssistantTurnID = nil
        }
        callerInterrupted()
        scheduleCallerSilence()
        recomputeState(scheduleSettle: false)
    }

    /// Releases `.callers` once the provider delegates the open user turn to the
    /// agent. OpenAI FramelessBidi (`ack_filler: false`) keeps the user turn open
    /// without sending `turn.done` until the client appends delegation context and
    /// the assistant starts speaking.
    func userDelegated(turnID: String? = nil) {
        guard userSpeaking else { return }
        releaseCallerTurn(turnID: turnID)
    }

    func userTurnEnded(turnID: String? = nil) {
        if userTurnCount == 0 {
            userTurnCount = 1
        }
        releaseCallerTurn(turnID: turnID)
    }

    func assistantTurnStarted(turnID: String? = nil) {
        cancelSettle()
        cancelCallerSilence()
        userSpeaking = false
        activeUserTurnID = nil
        activeAssistantTurnID = turnID
        assistantSpeaking = true
        scheduleAssistantSilence()
        recomputeState(scheduleSettle: false)
    }

    func assistantTurnEnded(turnID: String? = nil) {
        if let turnID, let activeAssistantTurnID, turnID != activeAssistantTurnID {
            return
        }
        cancelAssistantSilence()
        assistantSpeaking = false
        activeAssistantTurnID = nil
        recomputeState(scheduleSettle: true)
    }

    /// Cancels pending flush breath and drops non-result commentary nudges when
    /// the caller starts speaking or barges in. Substantive task results and
    /// blocking permissions remain queued until the line returns to `.free`.
    func callerInterrupted() {
        cancelSettle()
        owed.removeAll { !$0.kind.survivesInterruption }
    }

    func submit(_ item: Item) {
        guard alive else { return }
        if lineState == .free, owed.isEmpty, settleTask == nil {
            deliver(item)
            return
        }
        owe(item)
        if lineState == .free, settleTask == nil {
            scheduleSettleFlush()
        }
    }

    // MARK: - Private helpers

    private func owe(_ incoming: Item) {
        if let index = owed.firstIndex(where: { $0.key == incoming.key }) {
            owed[index] = Self.fold(existing: owed[index], incoming: incoming)
        } else {
            owed.append(incoming)
        }
    }

    static func fold(existing: Item, incoming: Item) -> Item {
        // Never downgrade a substantive result/permission to lower-priority commentary.
        if incoming.kind.priority < existing.kind.priority {
            return existing
        }
        if incoming.kind.priority > existing.kind.priority {
            return incoming
        }
        if incoming.appendOnFold, existing.appendOnFold, existing.kind == incoming.kind {
            if incoming.text == existing.text {
                return Item(
                    kind: incoming.kind,
                    key: incoming.key,
                    text: existing.text,
                    speak: existing.speak || incoming.speak,
                    delegationID: incoming.delegationID ?? existing.delegationID,
                    sourceSeq: incoming.sourceSeq ?? existing.sourceSeq,
                    appendOnFold: true
                )
            }
            let mergedText: String
            if incoming.text.hasPrefix(existing.text) {
                mergedText = incoming.text
            } else if existing.text.isEmpty {
                mergedText = incoming.text
            } else {
                mergedText = "\(existing.text)\n\(incoming.text)"
            }
            return Item(
                kind: incoming.kind,
                key: incoming.key,
                text: mergedText,
                speak: existing.speak || incoming.speak,
                delegationID: incoming.delegationID ?? existing.delegationID,
                sourceSeq: incoming.sourceSeq ?? existing.sourceSeq,
                appendOnFold: true
            )
        }
        return incoming
    }

    private func recomputeState(scheduleSettle: Bool) {
        let next: LineState
        if !alive {
            next = .dead
        } else if userSpeaking {
            next = .callers
        } else if assistantSpeaking {
            next = .busy
        } else {
            next = .free
        }
        lineState = next
        if next != .free {
            cancelSettle()
        } else if scheduleSettle, !owed.isEmpty {
            scheduleSettleFlush()
        }
    }

    private func scheduleSettleFlush() {
        cancelSettle()
        guard alive, lineState == .free, !owed.isEmpty else { return }
        if settleDelay == .zero {
            flushOwed()
            return
        }
        settleTask = Task { @MainActor [weak self, settleDelay] in
            do {
                try await Task.sleep(for: settleDelay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.settleTask = nil
            self.flushOwed()
        }
    }

    private func flushOwed() {
        guard alive, lineState == .free, !owed.isEmpty else { return }
        let items = owed.enumerated().sorted { lhs, rhs in
            if lhs.element.kind.priority != rhs.element.kind.priority {
                return lhs.element.kind.priority > rhs.element.kind.priority
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        owed.removeAll()
        for item in items {
            guard alive, lineState == .free else {
                owe(item)
                continue
            }
            deliver(item)
        }
    }

    private func cancelSettle() {
        settleTask?.cancel()
        settleTask = nil
    }

    private func releaseCallerTurn(turnID: String?) {
        if let turnID, let activeUserTurnID, turnID != activeUserTurnID {
            return
        }
        cancelCallerSilence()
        userSpeaking = false
        activeUserTurnID = nil
        recomputeState(scheduleSettle: true)
    }

    private func scheduleCallerSilence() {
        cancelCallerSilence()
        guard alive, userSpeaking, let timeout = callerSilenceTimeout else { return }
        let expectedTurnID = activeUserTurnID
        callerSilenceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.alive, self.userSpeaking,
                  self.activeUserTurnID == expectedTurnID else { return }
            self.callerSilenceTask = nil
            self.releaseCallerTurn(turnID: expectedTurnID)
        }
    }

    private func cancelCallerSilence() {
        callerSilenceTask?.cancel()
        callerSilenceTask = nil
    }

    private func scheduleAssistantSilence() {
        cancelAssistantSilence()
        guard alive, assistantSpeaking, let timeout = assistantSilenceTimeout else { return }
        let expectedTurnID = activeAssistantTurnID
        assistantSilenceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.alive, self.assistantSpeaking,
                  self.activeAssistantTurnID == expectedTurnID else { return }
            self.assistantSilenceTask = nil
            self.assistantTurnEnded(turnID: expectedTurnID)
        }
    }

    private func cancelAssistantSilence() {
        assistantSilenceTask?.cancel()
        assistantSilenceTask = nil
    }
}
