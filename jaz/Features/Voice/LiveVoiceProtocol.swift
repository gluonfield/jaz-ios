import Foundation

nonisolated enum LiveVoiceProvider: String, Sendable {
    case openai
    case openaiAPIKey = "openai-api-key"
    case claude

    static func parse(_ raw: String?) throws -> LiveVoiceProvider {
        guard let raw, let provider = LiveVoiceProvider(rawValue: raw) else {
            throw LiveVoiceError("Unsupported voice provider. Choose a provider in Voice settings.")
        }
        return provider
    }
}

nonisolated struct LiveVoiceError: LocalizedError, Equatable, Sendable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

nonisolated enum LiveVoiceEvent: Equatable, Sendable {
    case ready
    case closed
    case transcript(role: String, text: String, at: Double?, turnBased: Bool, replace: Bool, userTurnID: String?)
    case turnStarted(role: String, userTurnID: String)
    case transcriptDone(role: String, text: String, userTurnID: String?)
    case delegation(id: String, text: String?, at: Double?, turnBased: Bool, userTurnID: String?)
    case error(String)
}

nonisolated struct LiveVoiceDelegation: Equatable, Sendable {
    var id: String
    var text: String?
    var at: Double?
    var turnBased: Bool
    var userTurnID: String?
}

nonisolated struct LiveVoiceDiagnostic: Encodable, Sendable {
    var id: String
    var callID: String
    var stage: String
    var requestID: String?
    var userTurnID: String?
    var eventID: String?
    var sourceSeq: Int?
    var at: String
    var elapsedMS: Double
    var providerStartMS: Double?
    var providerEndMS: Double?
    var detail: String?

    enum CodingKeys: String, CodingKey {
        case id, stage, at, detail
        case callID = "call_id"
        case requestID = "request_id"
        case userTurnID = "user_turn_id"
        case eventID = "event_id"
        case sourceSeq = "source_seq"
        case elapsedMS = "elapsed_ms"
        case providerStartMS = "provider_start_ms"
        case providerEndMS = "provider_end_ms"
    }
}

nonisolated enum LiveVoiceProtocol {
    static func validateAnswerSDP(_ value: String?) throws -> String {
        guard let value, value.hasPrefix("v=0\r\n") || value.hasPrefix("v=0\n") else {
            throw LiveVoiceError("The voice provider returned an invalid connection answer. Please try again.")
        }
        return value
    }

    static func decodeOpenAIEvent(from json: [String: Any]) -> LiveVoiceEvent? {
        guard let type = json["type"] as? String else { return nil }
        switch type {
        case "session.started":
            return .ready
        case "session.closed":
            return .closed
        case "input_transcript.added", "output_transcript.added":
            let item = json["item"] as? [String: Any]
            let role = type == "input_transcript.added" ? "user" : "assistant"
            return .transcript(
                role: role,
                text: item?["text"] as? String ?? "",
                at: nil,
                turnBased: true,
                replace: false,
                userTurnID: nonEmptyString(item?["user_bidi_turn_id"])
            )
        case "turn.created":
            guard let turn = json["turn"] as? [String: Any],
                  let id = nonEmptyString(turn["id"]),
                  let role = turn["role"] as? String,
                  role == "user" || role == "assistant"
            else { return nil }
            return .turnStarted(role: role, userTurnID: id)
        case "turn.done":
            guard let turn = json["turn"] as? [String: Any],
                  let role = turn["role"] as? String,
                  role == "user" || role == "assistant"
            else { return nil }
            return .transcriptDone(
                role: role,
                text: turn["transcript"] as? String ?? "",
                userTurnID: nonEmptyString(turn["id"])
            )
        case "session.input_transcript.delta", "session.output_transcript.delta":
            let role = type == "session.input_transcript.delta" ? "user" : "assistant"
            return .transcript(
                role: role,
                text: json["delta"] as? String ?? "",
                at: doubleValue(json["start_ms"]),
                turnBased: false,
                replace: false,
                userTurnID: nil
            )
        case "delegation.created":
            guard let item = json["item"] as? [String: Any],
                  item["target"] as? String == "client",
                  let id = nonEmptyString(item["id"])
            else { return nil }
            let parts = (item["content"] as? [[String: Any]]) ?? []
            let joined = parts
                .filter { $0["type"] as? String == "input_text" }
                .map { $0["text"] as? String ?? "" }
                .joined(separator: "\n")
            return .delegation(
                id: id,
                text: joined.isEmpty ? nil : joined,
                at: nil,
                turnBased: true,
                userTurnID: nonEmptyString(item["user_bidi_turn_id"])
            )
        case "session.delegation.created":
            guard let delegation = json["delegation"] as? [String: Any],
                  delegation["target"] as? String == "client",
                  let id = nonEmptyString(delegation["id"])
            else { return nil }
            return .delegation(
                id: id,
                text: nil,
                at: doubleValue(json["offset_ms"]),
                turnBased: false,
                userTurnID: nil
            )
        case "error", "session.error":
            let nested = (json["error"] as? [String: Any])?["message"] as? String
            let top = json["message"] as? String
            return .error(nested ?? top ?? "The voice connection reported an error.")
        default:
            return nil
        }
    }

    static func contextEvents(
        provider: LiveVoiceProvider,
        text: String,
        speak: Bool,
        delegationID: String?
    ) -> [(eventID: String, type: String, delegationID: String?, payload: [String: Any])] {
        utf8Chunks(text, limit: 480).map { chunk in
            let eventID = UUID().uuidString.lowercased()
            if provider == .openai {
                let type = delegationID != nil ? "delegation.context.append" : "session.context.append"
                var payload: [String: Any] = [
                    "type": type,
                    "event_id": eventID,
                    "channel": speak ? "speakable" : "commentary",
                    "content": [["type": "input_text", "text": chunk]]
                ]
                if let delegationID {
                    payload["delegation_item_id"] = delegationID
                }
                return (eventID, type, delegationID, payload)
            } else {
                let type = speak ? "session.commentary.append" : "session.thinking.append"
                let payload: [String: Any] = [
                    "type": type,
                    "event_id": eventID,
                    "delegation_id": delegationID ?? NSNull(),
                    "content": chunk
                ]
                return (eventID, type, delegationID, payload)
            }
        }
    }

    static func utf8Chunks(_ text: String, limit: Int) -> [String] {
        var chunks: [String] = []
        var chunk = ""
        var size = 0
        for character in text {
            let bytes = String(character).utf8.count
            if size + bytes > limit, !chunk.isEmpty {
                chunks.append(chunk)
                chunk = ""
                size = 0
            }
            chunk.append(character)
            size += bytes
        }
        if !chunk.isEmpty {
            chunks.append(chunk)
        }
        return chunks
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    static func isoNow() -> String {
        ISO8601DateFormatter.voiceTimestamp.string(from: Date())
    }
}

private extension ISO8601DateFormatter {
    nonisolated(unsafe) static let voiceTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

/// Accumulates spoken and typed voice turns and extracts pending context when
/// delegating a request to the backing coding agent.
@MainActor
final class LiveVoiceRecorder {
    private struct PendingTurn {
        var id: String
        var role: String
        var text: String
        var at: Double?
    }

    let callID: String
    private(set) var lines: [LiveVoiceMessage] = []
    private var active: [String: LiveVoiceMessage] = [:]
    private var lastRole = ""
    private var pending: [PendingTurn] = []
    private var delivered: Set<String> = []

    init(callID: String = UUID().uuidString.lowercased()) {
        self.callID = callID
    }

    func acceptText(_ text: String) -> LiveVoiceMessage {
        let message = LiveVoiceMessage(
            id: UUID().uuidString.lowercased(),
            callID: callID,
            role: "user",
            text: text,
            at: LiveVoiceProtocol.isoNow()
        )
        pending.append(PendingTurn(id: message.id, role: message.role, text: text, at: nil))
        lines = Array((lines + [message]).suffix(20))
        return message
    }

    func accept(_ event: LiveVoiceEvent) -> LiveVoiceMessage? {
        let role: String
        let text: String
        let at: Double?
        let isDone: Bool
        let turnBased: Bool
        let replace: Bool

        switch event {
        case let .transcript(r, t, a, tb, rep, _):
            role = r
            text = t
            at = a
            isDone = false
            turnBased = tb
            replace = rep
        case let .transcriptDone(r, t, _):
            role = r
            text = t
            at = nil
            isDone = true
            turnBased = false
            replace = false
        default:
            return nil
        }

        if !isDone && !turnBased && lastRole != role {
            active.removeValue(forKey: role)
        }
        lastRole = role

        let previous = active[role]
        let message = LiveVoiceMessage(
            id: previous?.id ?? UUID().uuidString.lowercased(),
            callID: callID,
            role: role,
            text: (isDone || replace) ? text : (previous?.text ?? "") + text,
            at: previous?.at ?? LiveVoiceProtocol.isoNow()
        )

        if isDone {
            active.removeValue(forKey: role)
            let existingIndex = pending.firstIndex { $0.id == message.id }
            if !delivered.contains(message.id) {
                let finalTurn = PendingTurn(id: message.id, role: message.role, text: message.text, at: nil)
                pending.removeAll { $0.id == message.id }
                let insertionIndex = existingIndex.map { min($0, pending.count) } ?? pending.count
                pending.insert(finalTurn, at: insertionIndex)
            }
            delivered.remove(message.id)
        } else {
            active[role] = message
            if replace {
                pending.removeAll { $0.id == message.id }
            }
            pending.append(PendingTurn(id: message.id, role: message.role, text: text, at: at))
        }

        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if let index = lines.firstIndex(where: { $0.id == message.id }) {
            lines[index] = message
        } else {
            lines = Array((lines + [message]).suffix(20))
        }
        return message
    }

    func request(for delegation: LiveVoiceDelegation) -> (text: String, context: String)? {
        let includedIndices = pending.indices.filter { index in
            let turn = pending[index]
            guard let delegationAt = delegation.at, let turnAt = turn.at else { return true }
            return turnAt <= delegationAt
        }
        let included = includedIndices.map { pending[$0] }
        let hasUserSpeech = included.contains { $0.role == "user" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if (delegation.text?.isEmpty ?? true) && !hasUserSpeech {
            return nil
        }

        var merged: [(id: String, role: String, text: String)] = []
        for turn in included {
            if let last = merged.last, last.role == turn.role, last.id == turn.id {
                merged[merged.count - 1].text += turn.text
            } else {
                merged.append((turn.id, turn.role, turn.text))
            }
        }
        for turn in included {
            delivered.insert(turn.id)
        }
        let history = merged.map { "\($0.role == "user" ? "User" : "Voice"): \($0.text)" }.joined(separator: "\n")
        let removedSet = Set(includedIndices)
        pending = pending.enumerated().compactMap { removedSet.contains($0.offset) ? nil : $0.element }

        let latestUser = merged.last(where: { $0.role == "user" })?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestText: String
        if let explicit = delegation.text, !explicit.isEmpty {
            requestText = explicit
        } else if let latestUser, !latestUser.isEmpty {
            requestText = latestUser
        } else {
            requestText = "Please handle the latest spoken request."
        }
        return (requestText, history)
    }
}

nonisolated struct LiveVoiceQuestion: Equatable, Sendable {
    var id: String
    var text: String
}

nonisolated struct LiveVoiceTask: Sendable {
    var id: String
    var callID: String
    var delegationID: String?
    var userMessageSeq: Int?
    var userCreatedAt: String?
    var output: [String: String] = [:]
    var outputSeq: Int = 0
    var progress: String?
}

@MainActor
final class LiveVoiceAdmission {
    private final class Turn {
        var task: LiveVoiceTask
        var question: LiveVoiceQuestion?
        var finalText: String?
        var delegation: LiveVoiceDelegation?
        var submitted = false

        init(task: LiveVoiceTask, question: LiveVoiceQuestion?) {
            self.task = task
            self.question = question
        }
    }

    private let recorder: LiveVoiceRecorder
    private let questionProvider: () -> LiveVoiceQuestion?
    private let submitHandler: (LiveVoiceTask, String, String) -> Void
    private var turns: [String: Turn] = [:]
    private var consumed: Set<String> = []
    private var activeID: String?

    init(
        recorder: LiveVoiceRecorder,
        question: @escaping () -> LiveVoiceQuestion?,
        submit: @escaping (LiveVoiceTask, String, String) -> Void
    ) {
        self.recorder = recorder
        self.questionProvider = question
        self.submitHandler = submit
    }

    func begin(_ id: String) {
        activeID = id
        _ = capture(id)
    }

    private func capture(_ id: String) -> Turn {
        if let existing = turns[id] {
            return existing
        }
        let question = questionProvider()
        let activeQuestion = question.flatMap { consumed.contains($0.id) ? nil : $0 }
        let turn = Turn(task: LiveVoiceTask(id: id, callID: recorder.callID), question: activeQuestion)
        turns[id] = turn
        return turn
    }

    func transcript(_ event: LiveVoiceEvent, messageID: String) {
        switch event {
        case let .transcript(role, _, _, _, _, userTurnID):
            guard role == "user" else { return }
            let id = userTurnID ?? activeID ?? messageID
            _ = capture(id)
        case let .transcriptDone(role, text, userTurnID):
            guard role == "user" else { return }
            let id = userTurnID ?? activeID ?? messageID
            let turn = capture(id)
            turn.finalText = text
            admit(turn)
            if activeID == id {
                activeID = nil
            }
        default:
            break
        }
    }

    func delegate(_ delegation: LiveVoiceDelegation, providerDelegation: Bool = true) {
        let turn = capture(delegation.userTurnID ?? delegation.id)
        if providerDelegation, turn.task.delegationID == nil {
            turn.task.delegationID = delegation.id
        }
        turn.delegation = delegation
        admit(turn)
    }

    func accepted(_ id: String) {
        if let question = turns[id]?.question {
            consumed.insert(question.id)
        }
    }

    private func admit(_ turn: Turn) {
        if turn.submitted { return }
        if turn.question == nil && turn.delegation == nil { return }
        if turn.question != nil && turn.finalText == nil && (turn.delegation == nil || turn.delegation?.turnBased == true) {
            return
        }
        var requestDelegation = turn.delegation ?? LiveVoiceDelegation(id: turn.task.id, text: nil, at: nil, turnBased: false, userTurnID: nil)
        requestDelegation.id = turn.task.id
        if turn.question != nil, let finalText = turn.finalText {
            requestDelegation.text = finalText
        }
        guard let request = recorder.request(for: requestDelegation) else { return }
        turn.submitted = true
        let contextParts = [turn.question?.text, request.context.isEmpty ? "User: \(request.text)" : request.context].compactMap { $0 }
        submitHandler(turn.task, request.text, contextParts.joined(separator: "\n"))
    }
}
