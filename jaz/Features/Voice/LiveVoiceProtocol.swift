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

nonisolated struct LiveVoiceContextEvent: Sendable {
    var eventID: String
    var type: String
    var delegationID: String?
    var json: String
}

nonisolated struct OpenAIWireEvent: Decodable, Sendable {
    enum IdentityStatus: String {
        case match
        case mismatch
        case missing
        case unverifiedByProtocol = "unverified_by_protocol"
    }

    struct Turn: Decodable, Sendable {
        var id: String?
        var role: String?
        var transcript: String?
        var startMS: Double?
        var endMS: Double?

        enum CodingKeys: String, CodingKey {
            case id, role, transcript
            case startMS = "start_ms"
            case endMS = "end_ms"
        }
    }

    struct ContentPart: Decodable, Sendable {
        var type: String?
        var text: String?
    }

    struct Item: Decodable, Sendable {
        var id: String?
        var target: String?
        var text: String?
        var userBidiTurnID: String?
        var content: [ContentPart]?

        enum CodingKeys: String, CodingKey {
            case id, target, text, content
            case userBidiTurnID = "user_bidi_turn_id"
        }
    }

    struct Delegation: Decodable, Sendable {
        var id: String?
        var target: String?
    }

    struct ErrorBody: Decodable, Sendable {
        var message: String?
    }

    struct Session: Decodable, Sendable {
        let instructions: String?

        private enum CodingKeys: String, CodingKey {
            case instructions
        }

        init(from decoder: Decoder) {
            instructions = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .instructions)
        }
    }

    var type: String
    var delegationItemID: String?
    var delegationID: String?
    var clientEventID: String?
    var startMS: Double?
    var endMS: Double?
    var offsetMS: Double?
    var delta: String?
    var message: String?
    var item: Item?
    var turn: Turn?
    var delegation: Delegation?
    var error: ErrorBody?
    var session: Session?

    enum CodingKeys: String, CodingKey {
        case type, delta, message, item, turn, delegation, error, session
        case delegationItemID = "delegation_item_id"
        case delegationID = "delegation_id"
        case clientEventID = "client_event_id"
        case startMS = "start_ms"
        case endMS = "end_ms"
        case offsetMS = "offset_ms"
    }

    var isAppendAck: Bool {
        type == "delegation.context.appended"
            || type == "session.context.appended"
            || type == "session.thinking.appended"
            || type == "session.commentary.appended"
    }

    func instructionsIdentityStatus(expectedBotName: String) -> IdentityStatus? {
        switch type {
        case "session.created", "session.started", "session.updated":
            guard let instructions = session?.instructions, !instructions.trimmed.isEmpty else {
                // FramelessBidi session.started never echoes instructions over the wire.
                return type == "session.started" ? .unverifiedByProtocol : .missing
            }
            // Local's voice connect response omits the full prompt. Its leading
            // identity sentence can be checked against the bot's current title.
            let identity = "You are \(expectedBotName), "
            if instructions.hasPrefix(identity) {
                let role = instructions.dropFirst(identity.count)
                let matches = role.hasPrefix("the voice of this Jaz conversation.")
                    || role.hasPrefix("a natural, concise voice companion.")
                    || role.hasPrefix("on a live voice call")
                return matches ? .match : .mismatch
            }
            if instructions.hasPrefix("## Identity"),
               instructions.contains("Your name is \(expectedBotName).") {
                return .match
            }
            return .mismatch
        default:
            return nil
        }
    }

    func toLiveVoiceEvent() -> LiveVoiceEvent? {
        switch type {
        case "session.started":
            return .ready
        case "session.closed":
            return .closed
        case "input_transcript.added", "output_transcript.added":
            let role = type == "input_transcript.added" ? "user" : "assistant"
            // `user_bidi_turn_id` identifies the user's turn, not the assistant's `turn.id`.
            // Keying assistant partials by the user turn ID leaves them unmatched when the
            // assistant's `turn.done` arrives with its own `turn.id`, creating duplicates.
            return .transcript(
                role: role,
                text: item?.text ?? "",
                at: nil,
                turnBased: true,
                replace: false,
                userTurnID: role == "user" ? item?.userBidiTurnID?.nilIfEmpty : nil
            )
        case "turn.created":
            guard let id = turn?.id?.nilIfEmpty,
                  let role = turn?.role,
                  role == "user" || role == "assistant"
            else { return nil }
            return .turnStarted(role: role, userTurnID: id)
        case "turn.done":
            guard let role = turn?.role, role == "user" || role == "assistant" else { return nil }
            return .transcriptDone(
                role: role,
                text: turn?.transcript ?? "",
                userTurnID: turn?.id?.nilIfEmpty
            )
        case "session.input_transcript.delta", "session.output_transcript.delta":
            let role = type == "session.input_transcript.delta" ? "user" : "assistant"
            return .transcript(
                role: role,
                text: delta ?? "",
                at: startMS,
                turnBased: false,
                replace: false,
                userTurnID: nil
            )
        case "delegation.created":
            guard item?.target == "client", let id = item?.id?.nilIfEmpty else { return nil }
            let joined = (item?.content ?? [])
                .filter { $0.type == "input_text" }
                .map { $0.text ?? "" }
                .joined(separator: "\n")
            return .delegation(
                id: id,
                text: joined.isEmpty ? nil : joined,
                at: nil,
                turnBased: true,
                userTurnID: item?.userBidiTurnID?.nilIfEmpty
            )
        case "session.delegation.created":
            guard delegation?.target == "client", let id = delegation?.id?.nilIfEmpty else { return nil }
            return .delegation(
                id: id,
                text: nil,
                at: offsetMS,
                turnBased: false,
                userTurnID: nil
            )
        case "error", "session.error":
            return .error(error?.message ?? message ?? "The voice connection reported an error.")
        default:
            return nil
        }
    }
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

    static func contextEvents(
        provider: LiveVoiceProvider,
        text: String,
        speak: Bool,
        delegationID: String?
    ) -> [LiveVoiceContextEvent] {
        struct OpenAIContentPart: Encodable {
            let type = "input_text"
            let text: String
        }
        struct OpenAIAppendPayload: Encodable {
            let type: String
            let event_id: String
            let channel: String
            let content: [OpenAIContentPart]
            let delegation_item_id: String?
        }
        struct OpenAIAPIKeyAppendPayload: Encodable {
            let type: String
            let event_id: String
            let delegation_id: String?
            let content: String

            enum CodingKeys: String, CodingKey {
                case type, event_id, delegation_id, content
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(type, forKey: .type)
                try container.encode(event_id, forKey: .event_id)
                try container.encode(delegation_id, forKey: .delegation_id)
                try container.encode(content, forKey: .content)
            }
        }

        let encoder = JSONEncoder()
        return utf8Chunks(text, limit: 480).compactMap { chunk in
            let eventID = UUID().uuidString.lowercased()
            let type: String
            let encoded: Data?
            if provider == .openai {
                type = delegationID != nil ? "delegation.context.append" : "session.context.append"
                let payload = OpenAIAppendPayload(
                    type: type,
                    event_id: eventID,
                    channel: speak ? "speakable" : "commentary",
                    content: [OpenAIContentPart(text: chunk)],
                    delegation_item_id: delegationID
                )
                encoded = try? encoder.encode(payload)
            } else {
                type = speak ? "session.commentary.append" : "session.thinking.append"
                let payload = OpenAIAPIKeyAppendPayload(
                    type: type,
                    event_id: eventID,
                    delegation_id: delegationID,
                    content: chunk
                )
                encoded = try? encoder.encode(payload)
            }
            guard let encoded else { return nil }
            return LiveVoiceContextEvent(
                eventID: eventID,
                type: type,
                delegationID: delegationID,
                json: String(decoding: encoded, as: UTF8.self)
            )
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
}

/// Accumulates spoken and typed voice turns and extracts pending context when
/// delegating a request to the backing coding agent.
@MainActor
final class LiveVoiceRecorder {
    private struct TurnKey: Hashable {
        var role: String
        var turnID: String
    }

    private struct PendingTurn {
        var id: String
        var role: String
        var text: String
        var at: Double?
    }

    let callID: String
    private(set) var lines: [LiveVoiceMessage] = []
    private var active: [TurnKey: LiveVoiceMessage] = [:]
    private var latestTurnIDByRole: [String: String] = [:]
    private var finalizedMessageIDs: [TurnKey: String] = [:]
    private var lastRole = ""
    private var pending: [PendingTurn] = []
    private var delivered: Set<String> = []

    init(callID: String = UUID().uuidString.lowercased()) {
        self.callID = callID
    }

    func beginTurn(role: String, turnID: String) {
        let trimmed = turnID.trimmed
        guard !trimmed.isEmpty else { return }
        latestTurnIDByRole[role] = trimmed
    }

    func acceptText(_ text: String) -> LiveVoiceMessage {
        let message = LiveVoiceMessage(
            id: UUID().uuidString.lowercased(),
            callID: callID,
            role: "user",
            text: text,
            at: ISODate.formatFractional()
        )
        pending.append(PendingTurn(id: message.id, role: message.role, text: text, at: nil))
        lines.append(message)
        return message
    }

    func accept(_ event: LiveVoiceEvent) -> LiveVoiceMessage? {
        let role: String
        let text: String
        let at: Double?
        let isDone: Bool
        let turnBased: Bool
        let replace: Bool
        let explicitTurnID: String?

        switch event {
        case let .transcript(r, t, a, tb, rep, uid):
            role = r
            text = t
            at = a
            isDone = false
            turnBased = tb
            replace = rep
            explicitTurnID = uid?.trimmed.nilIfEmpty
        case let .transcriptDone(r, t, uid):
            role = r
            text = t
            at = nil
            isDone = true
            turnBased = false
            replace = false
            explicitTurnID = uid?.trimmed.nilIfEmpty
        default:
            return nil
        }

        if let explicitTurnID {
            latestTurnIDByRole[role] = explicitTurnID
        }

        let resolvedTurnID: String
        if let explicitTurnID {
            resolvedTurnID = explicitTurnID
        } else if (turnBased || isDone), let latest = latestTurnIDByRole[role] {
            resolvedTurnID = latest
        } else {
            resolvedTurnID = ""
        }

        let key = TurnKey(role: role, turnID: resolvedTurnID)
        let fallbackKey = TurnKey(role: role, turnID: "")

        if !isDone, !resolvedTurnID.isEmpty, finalizedMessageIDs[key] != nil {
            return nil
        }

        if !isDone && !turnBased && resolvedTurnID.isEmpty && lastRole != role {
            active.removeValue(forKey: fallbackKey)
        }
        lastRole = role

        let previous: LiveVoiceMessage?
        if let direct = active[key] {
            previous = direct
        } else if !resolvedTurnID.isEmpty, let unkeyed = active.removeValue(forKey: fallbackKey) {
            previous = unkeyed
        } else if isDone, role == "assistant",
                  let mismatchedKey = matchingActiveAssistantKey(for: text) {
            previous = active.removeValue(forKey: mismatchedKey)
        } else if isDone, !resolvedTurnID.isEmpty,
                  let existingID = finalizedMessageIDs[key],
                  let existingLine = lines.first(where: { $0.id == existingID }) {
            previous = existingLine
        } else {
            previous = nil
        }

        let message = LiveVoiceMessage(
            id: previous?.id ?? UUID().uuidString.lowercased(),
            callID: callID,
            role: role,
            text: (isDone || replace) ? text : (previous?.text ?? "") + text,
            at: previous?.at ?? ISODate.formatFractional()
        )

        if isDone {
            active.removeValue(forKey: key)
            if !resolvedTurnID.isEmpty {
                finalizedMessageIDs[key] = message.id
            }
            if latestTurnIDByRole[role] == resolvedTurnID {
                latestTurnIDByRole.removeValue(forKey: role)
            }
            let existingIndex = pending.firstIndex { $0.id == message.id }
            if !delivered.contains(message.id) {
                let finalTurn = PendingTurn(id: message.id, role: message.role, text: message.text, at: nil)
                pending.removeAll { $0.id == message.id }
                let insertionIndex = existingIndex.map { min($0, pending.count) } ?? pending.count
                pending.insert(finalTurn, at: insertionIndex)
            }
            delivered.remove(message.id)
        } else {
            active[key] = message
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
            lines.append(message)
        }
        return message
    }

    /// Adopts the latest active assistant partial whose key differed from `turn.done`'s ID
    /// when its accumulated text matches or prefixes the finalized transcript.
    private func matchingActiveAssistantKey(for finalText: String) -> TurnKey? {
        let normalizedFinal = finalText.trimmed
        guard !normalizedFinal.isEmpty else { return nil }
        for line in lines.reversed() where line.role == "assistant" {
            guard let matched = active.first(where: { $0.key.role == "assistant" && $0.value.id == line.id }) else {
                continue
            }
            let partial = matched.value.text.trimmed
            guard !partial.isEmpty else { continue }
            if normalizedFinal == partial || normalizedFinal.hasPrefix(partial) {
                return matched.key
            }
        }
        return nil
    }

    /// Returns any in-progress partial turns that never received `transcriptDone`
    /// so call teardown can persist them once.
    func drainUnfinalizedMessages() -> [LiveVoiceMessage] {
        guard !active.isEmpty else { return [] }
        let activeIDs = Set(active.values.map(\.id))
        let ordered = lines.filter { activeIDs.contains($0.id) && !$0.text.trimmed.isEmpty }
        active.removeAll()
        latestTurnIDByRole.removeAll()
        return ordered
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
    private let canAdmitProviderDelegation: () -> Bool
    private let onRejectedDelegation: ((String) -> Void)?
    private let submitHandler: (LiveVoiceTask, String, String) -> Void
    private var turns: [String: Turn] = [:]
    private var consumed: Set<String> = []
    private var activeID: String?

    init(
        recorder: LiveVoiceRecorder,
        question: @escaping () -> LiveVoiceQuestion?,
        canAdmitProviderDelegation: @escaping () -> Bool = { true },
        onRejectedDelegation: ((String) -> Void)? = nil,
        submit: @escaping (LiveVoiceTask, String, String) -> Void
    ) {
        self.recorder = recorder
        self.questionProvider = question
        self.canAdmitProviderDelegation = canAdmitProviderDelegation
        self.onRejectedDelegation = onRejectedDelegation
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
        if providerDelegation, !canAdmitProviderDelegation() {
            onRejectedDelegation?("no-caller-speech")
            return
        }
        let preferredKey = delegation.userTurnID ?? delegation.id
        let key: String
        if let existing = turns[preferredKey],
           existing.submitted,
           providerDelegation,
           existing.task.delegationID != delegation.id {
            key = delegation.id
        } else {
            key = preferredKey
        }
        let turn = capture(key)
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
