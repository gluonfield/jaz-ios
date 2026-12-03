import Foundation

/// Tracks assistant speech and caller barge-in transitions across FramelessBidi
/// (`turn.created`/`turn.done` + early `input_transcript.added`), Public Live
/// (delta-only transcripts), and Claude voice (`message_start`/`transcript_interim`).
@MainActor
struct LiveVoiceBargeInTracker {
    struct BargeInEnd: Equatable {
        let startedAt: ContinuousClock.Instant
    }

    /// FramelessBidi often delivers `turn.done(assistant)` ~10 ms before `turn.created(user)`.
    static let postTurnWindow: Duration = .milliseconds(250)
    /// Delta-only providers (`openai-api-key`) omit `turn.done(assistant)`; expire
    /// speaking state after silence so normal turn-taking never false-triggers barge-in.
    static let deltaSpeakingTTL: Duration = .milliseconds(1_500)

    private var assistantTurnActive = false
    private var assistantDeltaAt: ContinuousClock.Instant?
    private var assistantEndedAt: ContinuousClock.Instant?
    private var lastAssistantMessageID: String?
    private var interruptedAssistantMessageID: String?
    private(set) var startedAt: ContinuousClock.Instant?

    mutating func reset() {
        assistantTurnActive = false
        assistantDeltaAt = nil
        assistantEndedAt = nil
        lastAssistantMessageID = nil
        interruptedAssistantMessageID = nil
        startedAt = nil
    }

    mutating func onUserTurnStarted(now: ContinuousClock.Instant = .now) -> Bool {
        triggerIfNeeded(now: now)
    }

    mutating func onAssistantTurnStarted() -> (clearDuck: Bool, ended: BargeInEnd?) {
        beginAssistantSpeech(explicitTurn: true, now: .now)
    }

    mutating func onTranscript(
        role: String,
        messageID: String,
        isFinal: Bool,
        now: ContinuousClock.Instant = .now
    ) -> (bargeIn: Bool, clearDuck: Bool, ended: BargeInEnd?) {
        guard !isFinal else { return (false, false, nil) }
        if role == "user" {
            return (triggerIfNeeded(now: now), false, nil)
        }
        if role == "assistant" {
            lastAssistantMessageID = messageID
            if messageID != interruptedAssistantMessageID {
                let result = beginAssistantSpeech(explicitTurn: false, now: now)
                return (false, result.clearDuck, result.ended)
            }
        }
        return (false, false, nil)
    }

    mutating func onTurnFinished(role: String, now: ContinuousClock.Instant = .now) -> BargeInEnd? {
        if role == "user" {
            guard let started = startedAt, !assistantTurnActive else { return nil }
            startedAt = nil
            return BargeInEnd(startedAt: started)
        }
        if role == "assistant" {
            let ended = startedAt.map(BargeInEnd.init)
            startedAt = nil
            assistantTurnActive = false
            assistantDeltaAt = nil
            assistantEndedAt = ended == nil ? now : nil
            return ended
        }
        return nil
    }

    private func isAssistantActiveOrJustEnded(now: ContinuousClock.Instant) -> Bool {
        if assistantTurnActive {
            return true
        }
        if let deltaAt = assistantDeltaAt, (now - deltaAt) <= Self.deltaSpeakingTTL {
            return true
        }
        if let endedAt = assistantEndedAt, (now - endedAt) <= Self.postTurnWindow {
            return true
        }
        return false
    }

    private mutating func triggerIfNeeded(now: ContinuousClock.Instant) -> Bool {
        guard startedAt == nil, isAssistantActiveOrJustEnded(now: now) else { return false }
        assistantTurnActive = false
        assistantDeltaAt = nil
        assistantEndedAt = nil
        interruptedAssistantMessageID = lastAssistantMessageID
        startedAt = now
        return true
    }

    private mutating func beginAssistantSpeech(
        explicitTurn: Bool,
        now: ContinuousClock.Instant
    ) -> (clearDuck: Bool, ended: BargeInEnd?) {
        let ended = startedAt.map(BargeInEnd.init)
        startedAt = nil
        interruptedAssistantMessageID = nil
        assistantEndedAt = nil
        if explicitTurn {
            assistantTurnActive = true
        } else {
            assistantDeltaAt = now
        }
        return (true, ended)
    }
}
