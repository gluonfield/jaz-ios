import Foundation

/// Pure snapshot-projection and agent-task context helpers mirroring desktop's
/// `transcript.ts`, `delegation.ts`, `question.ts`, and `sessionEvents.ts`.
nonisolated enum LiveVoiceContext {
    struct Snapshot: Decodable, Sendable {
        var session: SessionInfo
        var messages: [MessageInfo]
        var events: [EventInfo]
        var latestEventSeq: Int
        var acpState: String?
        var acpError: String?
        var acpToolCalls: [ToolCallInfo]
        var acpPermissions: [PermissionInfo]

        enum CodingKeys: String, CodingKey {
            case session, messages, events
            case latestEventSeq = "latest_event_seq"
            case acpState = "acp_state"
            case acpError = "acp_error"
            case acpToolCalls = "acp_tool_calls"
            case acpPermissions = "acp_permissions"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            session = try container.decodeIfPresent(SessionInfo.self, forKey: .session) ?? SessionInfo()
            messages = try container.decodeIfPresent([MessageInfo].self, forKey: .messages) ?? []
            let rawEvents = try container.decodeIfPresent([EventInfo].self, forKey: .events) ?? []
            events = LiveVoiceContext.coalesceSessionEvents(rawEvents)
            latestEventSeq = try container.decodeIfPresent(Int.self, forKey: .latestEventSeq) ?? 0
            acpState = try container.decodeIfPresent(String.self, forKey: .acpState)
            acpError = try container.decodeIfPresent(String.self, forKey: .acpError)
            acpToolCalls = (try container.decodeIfPresent([ToolCallInfo].self, forKey: .acpToolCalls) ?? []).filter { !$0.id.isEmpty }
            acpPermissions = (try container.decodeIfPresent([PermissionInfo].self, forKey: .acpPermissions) ?? []).filter { !$0.id.isEmpty }
        }
    }

    struct SessionInfo: Decodable, Sendable {
        var id = ""
        var title = ""
        var status = ""
        var error: String?
        var sourceType: String?
        var model: String?
        var agent: String?
        var cwd: String?
        var pendingSteerMessage: String?

        private struct RuntimeRef: Decodable {
            var agent: String?
            var cwd: String?
        }

        enum CodingKeys: String, CodingKey {
            case id, title, status, error, model
            case sourceType = "source_type"
            case runtimeRef = "runtime_ref"
            case pendingSteerMessage = "pending_steer_message"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
            title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
            error = try container.decodeIfPresent(String.self, forKey: .error)
            sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType)
            model = try container.decodeIfPresent(String.self, forKey: .model)
            let runtime = try container.decodeIfPresent(RuntimeRef.self, forKey: .runtimeRef)
            agent = runtime?.agent
            cwd = runtime?.cwd
            pendingSteerMessage = try container.decodeIfPresent(String.self, forKey: .pendingSteerMessage)
        }
    }

    struct MessageInfo: Decodable, Sendable {
        struct VoiceContextRef: Sendable {
            var id: String
            var requestID: String
        }

        var seq: Int
        var role: String
        var content: String
        var createdAt: String
        var voiceContexts: [VoiceContextRef]

        private struct Block: Decodable {
            var type: String?
            var id: String?
            var requestID: String?

            enum CodingKeys: String, CodingKey {
                case type, id
                case requestID = "request_id"
            }
        }

        enum CodingKeys: String, CodingKey {
            case seq, role, content, blocks
            case createdAt = "created_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            seq = try container.decodeIfPresent(Int.self, forKey: .seq) ?? 0
            role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
            content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
            createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
            let blocks = try container.decodeIfPresent([Block].self, forKey: .blocks) ?? []
            voiceContexts = blocks.compactMap { block in
                guard block.type == "voice_context", let id = block.id, let requestID = block.requestID else { return nil }
                return VoiceContextRef(id: id, requestID: requestID)
            }
        }
    }

    struct ToolCallInfo: Decodable, Sendable {
        var id: String
        var title: String
        var kind: String
        var status: String

        enum CodingKeys: String, CodingKey {
            case id, title, kind, status
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
            title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
            status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        }
    }

    struct PermissionInfo: Decodable, Sendable {
        var id: String
        var status: String
        var title: String?
        var origin: String?
        var sessionID: String?
        var turnStartedAt: String?
        var afterMessageSeq: Int?
        var questions: [JSONValue]

        var questionTexts: [String] {
            questions.compactMap { value in
                guard case let .object(obj) = value, case let .string(text) = obj["question"] else { return nil }
                return text
            }
        }

        enum CodingKeys: String, CodingKey {
            case id, status, title, origin, questions
            case sessionID = "session_id"
            case turnStartedAt = "turn_started_at"
            case afterMessageSeq = "after_message_seq"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
            status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
            title = try container.decodeIfPresent(String.self, forKey: .title)
            origin = try container.decodeIfPresent(String.self, forKey: .origin)
            sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
            turnStartedAt = try container.decodeIfPresent(String.self, forKey: .turnStartedAt)
            afterMessageSeq = try container.decodeIfPresent(Int.self, forKey: .afterMessageSeq)
            questions = try container.decodeIfPresent([JSONValue].self, forKey: .questions) ?? []
        }
    }

    struct EventInfo: Decodable, Sendable {
        var seq: Int
        var sessionID: String
        var type: String
        var content: String?
        var at: String
        var projectionKey: String?
        var projectionOp: String?
        var acpID: String?
        var acpState: String?
        var acpError: String?
        var acpOrigin: String?
        var acpAssistant: String?
        var acpThought: String?
        var acpTextRunID: String?
        var acpToolCalls: [ToolCallInfo]
        var acpPermissions: [PermissionInfo]?
        var roomSpeaker: String?
        var roomBotID: String?
        var roomText: String?
        var voice: LiveVoiceMessage?
        var permission: PermissionInfo?

        private struct ACPPayload: Decodable {
            var id: String?
            var state: String?
            var error: String?
            var origin: String?
            var assistant: String?
            var thought: String?
            var textRunID: String?
            var toolCalls: [ToolCallInfo]?
            var permissions: [PermissionInfo]?

            enum CodingKeys: String, CodingKey {
                case id, state, error, origin, assistant, thought, permissions
                case textRunID = "text_run_id"
                case toolCalls = "tool_calls"
            }
        }

        private struct RoomPayload: Decodable {
            var speaker: String?
            var botID: String?
            var text: String?

            enum CodingKeys: String, CodingKey {
                case speaker, text
                case botID = "bot_id"
            }
        }

        enum CodingKeys: String, CodingKey {
            case seq, type, content, at, acp, voice, permission
            case sessionID = "session_id"
            case projectionKey = "projection_key"
            case projectionOp = "projection_op"
            case roomMessage = "room_message"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            seq = try container.decodeIfPresent(Int.self, forKey: .seq) ?? 0
            sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
            content = try container.decodeIfPresent(String.self, forKey: .content)
            at = try container.decodeIfPresent(String.self, forKey: .at) ?? ""
            projectionKey = try container.decodeIfPresent(String.self, forKey: .projectionKey)
            projectionOp = try container.decodeIfPresent(String.self, forKey: .projectionOp)

            let acp = try container.decodeIfPresent(ACPPayload.self, forKey: .acp)
            acpID = acp?.id
            acpState = acp?.state
            acpError = acp?.error
            acpOrigin = acp?.origin
            acpAssistant = acp?.assistant
            acpThought = acp?.thought
            acpTextRunID = acp?.textRunID
            acpToolCalls = (acp?.toolCalls ?? []).filter { !$0.id.isEmpty }
            acpPermissions = acp?.permissions?.filter { !$0.id.isEmpty }

            let room = try container.decodeIfPresent(RoomPayload.self, forKey: .roomMessage)
            roomSpeaker = room?.speaker
            roomBotID = room?.botID
            roomText = room?.text

            voice = try? container.decode(LiveVoiceMessage.self, forKey: .voice)

            let decodedPermission = try container.decodeIfPresent(PermissionInfo.self, forKey: .permission)
            permission = decodedPermission.flatMap { $0.id.isEmpty ? nil : $0 }
        }
    }

    struct TaskUpdate: Equatable, Sendable {
        var state: String
        var text: String

        var isFinished: Bool {
            state == "completed" || state == "failed" || state == "cancelled" || state == "superseded"
        }
    }

    static func mergeSessionEvent(_ previous: [EventInfo], _ event: EventInfo) -> [EventInfo] {
        let key = event.projectionKey ?? ""
        var keyIndex = -1
        for (index, candidate) in previous.enumerated() {
            if event.seq != 0, candidate.sessionID == event.sessionID, candidate.seq == event.seq {
                return previous
            }
            if !key.isEmpty, (candidate.projectionKey ?? "") == key {
                keyIndex = index
            }
        }
        if keyIndex == -1 {
            return previous + [event]
        }
        if event.seq != 0, previous[keyIndex].seq >= event.seq {
            return previous
        }
        var next = previous
        next[keyIndex] = event.projectionOp == "append" ? appendProjection(previous[keyIndex], event) : event
        return next
    }

    static func coalesceSessionEvents(_ events: [EventInfo]) -> [EventInfo] {
        let ordered = events.enumerated().sorted { lhs, rhs in
            let comparison = compareEvents(lhs.element, rhs.element)
            return comparison != 0 ? comparison < 0 : lhs.offset < rhs.offset
        }
        var projected: [EventInfo] = []
        var seenSeq: Set<String> = []
        var byKey: [String: Int] = [:]
        for (_, event) in ordered {
            let seqKey = event.seq != 0 ? "\(event.sessionID):\(event.seq)" : ""
            if !seqKey.isEmpty, seenSeq.contains(seqKey) {
                continue
            }
            if !seqKey.isEmpty {
                seenSeq.insert(seqKey)
            }
            let key = event.projectionKey ?? ""
            if !key.isEmpty, let index = byKey[key] {
                projected[index] = event.projectionOp == "append" ? appendProjection(projected[index], event) : event
            } else {
                if !key.isEmpty {
                    byKey[key] = projected.count
                }
                projected.append(event)
            }
        }
        return projected.sorted { compareEvents($0, $1) < 0 }
    }

    static func threadEvents(in snapshot: Snapshot) -> [EventInfo] {
        let filtered = snapshot.events.filter { event in
            event.sessionID == snapshot.session.id && (event.acpID == nil || event.acpID == "" || event.acpID == snapshot.session.id)
        }
        return coalesceSessionEvents(filtered)
    }

    static func toolContext(for snapshot: Snapshot) -> String {
        var order: [String] = []
        var tools: [String: ToolCallInfo] = [:]
        for tool in snapshot.acpToolCalls + threadEvents(in: snapshot).flatMap(\.acpToolCalls) {
            if tools[tool.id] == nil {
                order.append(tool.id)
            }
            tools[tool.id] = tool
        }
        let summary = order.suffix(8).compactMap { tools[$0] }.map { tool -> String in
            let label = !tool.title.isEmpty ? tool.title : (!tool.kind.isEmpty ? tool.kind : "tool")
            return "\(String(label.prefix(300))): \(tool.status)"
        }.joined(separator: "\n")
        return "Recorded agent tool calls:\n\(summary.isEmpty ? "No tool calls recorded in the supplied history." : summary)"
    }

    static func chatContext(for snapshot: Snapshot, activeCallID: String? = nil) -> String {
        let session = snapshot.session
        let events = threadEvents(in: snapshot)
        var entries: [(role: String, text: String, at: String)] = []
        for message in snapshot.messages where message.role == "user" || message.role == "assistant" {
            entries.append((message.role, message.content, message.createdAt))
        }
        for reply in replies(in: snapshot, events: events) {
            entries.append(("assistant", reply.text, reply.event.at))
        }
        for event in events {
            if let voice = event.voice, voice.callID != activeCallID {
                entries.append((voice.role, voice.text, voice.at))
            }
        }
        entries.sort { timestamp($0.at) < timestamp($1.at) }
        let tail = Array(entries.suffix(12))

        var recent: [String] = []
        var remaining = 12_000
        for entry in tail.reversed() {
            guard remaining > 0 else { break }
            let formatted = String("\(entry.role): \(String(entry.text.prefix(3_000)))".prefix(remaining))
            recent.insert(formatted, at: 0)
            remaining -= formatted.count + 1
        }

        let lines = [
            "Current chat context (background only; earlier actions may already be complete):",
            "Thread: \(session.title.isEmpty ? session.id : session.title)",
            "Selected agent: \(session.agent?.nilIfEmpty ?? "unknown")",
            "Selected agent model: \(session.model?.nilIfEmpty ?? "unknown")",
            "Workspace: \(session.cwd?.nilIfEmpty ?? "unknown")",
            "Agent status: \(session.status)",
            toolContext(for: snapshot),
            "Recent conversation:"
        ] + recent
        return String(lines.joined(separator: "\n").prefix(16_000))
    }

    static func normalizeStreamedCloudEvent(_ event: EventInfo, sessionID: String) -> EventInfo {
        if event.type == "acp",
           event.content?.isEmpty != false,
           let assistant = event.acpAssistant,
           !assistant.isEmpty {
            var normalized = event
            normalized.type = "acp_message"
            normalized.content = assistant
            if normalized.projectionKey == nil {
                normalized.projectionKey = "acp_text:\(sessionID):live"
                normalized.projectionOp = "replace"
            }
            return normalized
        }
        return event
    }

    static func agentRunning(in snapshot: Snapshot) -> Bool {
        let status = snapshot.session.status
        return status == "running" || status == "queued" || status == "starting"
            || snapshot.acpState == "running" || snapshot.acpState == "starting"
    }

    static func taskActivity(for task: LiveVoiceTask, in snapshot: Snapshot) -> String {
        guard let userSeq = task.userMessageSeq, let userAt = task.userCreatedAt else { return "working" }
        let window = taskWindow(userSeq: userSeq, userCreatedAt: userAt, snapshot: snapshot)
        let latest = window.events.last { $0.type == "acp_thought" || $0.type == "acp_message" || $0.type == "acp_tool" }
        return latest?.type == "acp_thought" ? "thinking" : "working"
    }

    static func replyChunks(for task: inout LiveVoiceTask, in snapshot: Snapshot) -> [(text: String, seq: Int)] {
        guard let userSeq = task.userMessageSeq, let userAt = task.userCreatedAt else { return [] }
        let list = replies(in: snapshot, events: taskWindow(userSeq: userSeq, userCreatedAt: userAt, snapshot: snapshot).events)
        var chunks: [(text: String, seq: Int)] = []
        for (reply, text) in list {
            let key = reply.projectionKey?.nilIfEmpty ?? reply.acpTextRunID?.nilIfEmpty ?? String(reply.seq)
            let sent = task.output[key] ?? ""
            if sent.isEmpty && reply.seq < task.outputSeq {
                continue
            }
            if text == sent {
                continue
            }
            let delta = text.hasPrefix(sent) ? String(text.dropFirst(sent.count)) : "Updated agent reply: \(text)"
            if !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append((delta, reply.seq))
                task.output[key] = text
                task.outputSeq = max(task.outputSeq, reply.seq)
            }
        }
        return chunks
    }

    /// Recovers any unsent final assistant message text when a completed Jaz Cloud
    /// snapshot flushes `assistant_delta` out of `events[]` into `messages[]`.
    static func completedReplyTail(for task: inout LiveVoiceTask, in snapshot: Snapshot) -> (text: String, seq: Int)? {
        guard snapshot.session.sourceType != "bot",
              let userSeq = task.userMessageSeq,
              let userAt = task.userCreatedAt,
              !task.output.isEmpty
        else { return nil }

        let window = taskWindow(userSeq: userSeq, userCreatedAt: userAt, snapshot: snapshot)
        guard let writtenMessage = window.after.last(where: { message in
            message.role == "assistant" && (window.nextUser == nil || message.seq < (window.nextUser?.seq ?? Int.max))
        }) else { return nil }

        let rawWritten = writtenMessage.content
        let trimmedWritten = rawWritten.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWritten.isEmpty else { return nil }

        for sent in task.output.values {
            let trimmedSent = sent.trimmingCharacters(in: .whitespacesAndNewlines)
            if sent == rawWritten || trimmedSent == trimmedWritten || sent.hasSuffix(rawWritten) {
                return nil
            }
        }

        let longestPrefix = task.output.values
            .filter { !$0.isEmpty && rawWritten.hasPrefix($0) }
            .max(by: { $0.count < $1.count })
        let delta = longestPrefix.map { String(rawWritten.dropFirst($0.count)) } ?? rawWritten
        guard !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        task.output["message:\(writtenMessage.seq)"] = rawWritten
        task.outputSeq = max(task.outputSeq, writtenMessage.seq)
        return (delta, writtenMessage.seq)
    }

    static func taskUpdate(for task: inout LiveVoiceTask, in snapshot: Snapshot) -> TaskUpdate {
        if task.userMessageSeq == nil {
            if let matched = snapshot.messages.first(where: { message in
                message.role == "user" && message.voiceContexts.contains { $0.id == task.callID && $0.requestID == task.id }
            }) {
                task.userMessageSeq = matched.seq
                task.userCreatedAt = matched.createdAt
            }
        }
        guard let userSeq = task.userMessageSeq, let userAt = task.userCreatedAt else {
            if snapshot.session.status == "interrupted" || snapshot.session.status == "cancelled" || snapshot.session.status == "canceled" {
                return TaskUpdate(state: "cancelled", text: "The agent task was cancelled.")
            }
            if snapshot.session.status == "error" || snapshot.session.status == "failed" {
                return TaskUpdate(state: "failed", text: snapshot.acpError?.nilIfEmpty ?? snapshot.session.error?.nilIfEmpty ?? "The agent could not start the request.")
            }
            if snapshot.session.status == "idle" && (snapshot.session.pendingSteerMessage?.isEmpty ?? true) {
                return TaskUpdate(state: "superseded", text: "The request was changed or removed in the chat. Check the thread for its current result.")
            }
            return TaskUpdate(state: "running", text: "The agent is starting the request.")
        }

        let window = taskWindow(userSeq: userSeq, userCreatedAt: userAt, snapshot: snapshot)
        let terminal = window.events.last { event in
            event.acpState == "idle" || event.acpState == "failed" || event.acpState == "cancelled"
        }
        if window.nextUser != nil && terminal == nil {
            return TaskUpdate(state: "superseded", text: "The agent is handling a newer instruction in the thread.")
        }
        let pendingPermission = snapshot.acpPermissions.first { $0.status == "pending" }
        if let permission = pendingPermission, !permission.questions.isEmpty, window.nextUser == nil {
            struct PendingQuestionPayload: Encodable {
                let request_id: String
                let questions: [JSONValue]
            }
            let json = encodeCompactJSON(PendingQuestionPayload(request_id: permission.id, questions: permission.questions))
            return TaskUpdate(
                state: "waiting",
                text: "Waiting for the user's answer: \(permission.questionTexts.joined(separator: "\n"))\nPending question: \(json)"
            )
        }
        if let permission = pendingPermission, window.nextUser == nil {
            return TaskUpdate(state: "approval", text: "The agent needs your approval in the chat: \(permission.title?.nilIfEmpty ?? "review the pending request").")
        }
        if !agentRunning(in: snapshot) || terminal != nil {
            if terminal?.acpState == "cancelled" || (window.nextUser == nil && (snapshot.acpState == "cancelled" || snapshot.session.status == "interrupted")) {
                return TaskUpdate(state: "cancelled", text: "The agent task was cancelled.")
            }
            let error = terminal?.acpError?.nilIfEmpty ?? (window.nextUser == nil ? (snapshot.acpError?.nilIfEmpty ?? snapshot.session.error?.nilIfEmpty) : nil)
            if error != nil || terminal?.acpState == "failed" {
                return TaskUpdate(state: "failed", text: error ?? "The agent task failed.")
            }
            let written: String?
            if snapshot.session.sourceType == "bot" {
                written = nil
            } else {
                written = window.after.last { message in
                    message.role == "assistant" && (window.nextUser == nil || message.seq < (window.nextUser?.seq ?? Int.max))
                }?.content
            }
            let answer = replies(in: snapshot, events: window.events).last?.text.nilIfEmpty ?? written?.nilIfEmpty
            if let answer {
                return TaskUpdate(state: "completed", text: answer)
            }
            return TaskUpdate(state: "completed", text: "The agent finished without a written answer. Check the chat for its tool results.")
        }
        return TaskUpdate(state: "running", text: "The agent is working on the request.")
    }

    static func unansweredQuestion(in snapshot: Snapshot) -> LiveVoiceQuestion? {
        // Scope strictly to live pending permissions so historical questions or
        // cancelled prompts never hijack new voice utterances.
        guard let question = snapshot.acpPermissions.last(where: { $0.status == "pending" && !$0.questions.isEmpty }) else {
            return nil
        }
        let events = threadEvents(in: snapshot)
        if let asked = events.last(where: { $0.type == "permission_request" && $0.permission?.id == question.id }) {
            let later = events.filter { $0.seq > asked.seq }
            if later.contains(where: {
                $0.type == "permission_response"
                    && $0.permission?.id == question.id
                    && $0.permission?.status != "pending"
            }) {
                return nil
            }
            if later.contains(where: { $0.acpOrigin == "user_stop" }) {
                return nil
            }
        }
        let answeredByMessage = snapshot.messages.contains { message in
            guard message.role == "user" else { return false }
            if let afterSeq = question.afterMessageSeq {
                return message.seq > afterSeq
            }
            return false
        }
        if answeredByMessage {
            return nil
        }
        struct UnansweredQuestionPayload: Encodable {
            let request_id: String
            let session_id: String
            let questions: [JSONValue]
            let status: String
            let turn_started_at: String?
        }
        let payload = UnansweredQuestionPayload(
            request_id: question.id,
            session_id: question.sessionID ?? snapshot.session.id,
            questions: question.questions,
            status: question.status,
            turn_started_at: question.turnStartedAt
        )
        let text = [
            "Pending conversational question awaiting user answer.",
            encodeCompactJSON(payload)
        ].joined(separator: "\n")
        return LiveVoiceQuestion(id: question.id, text: text)
    }

    // MARK: - Private helpers

    private static func replies(in snapshot: Snapshot, events: [EventInfo]) -> [(event: EventInfo, text: String)] {
        let isBot = snapshot.session.sourceType == "bot"
        return events.compactMap { event in
            let text: String?
            if isBot {
                text = (event.roomSpeaker == "bot" && event.roomBotID == snapshot.session.id) ? event.roomText : nil
            } else {
                text = event.type == "acp_message" ? event.content : nil
            }
            guard let text, !text.isEmpty else { return nil }
            return (event, text)
        }
    }

    private static func taskWindow(
        userSeq: Int,
        userCreatedAt: String,
        snapshot: Snapshot
    ) -> (after: [MessageInfo], nextUser: MessageInfo?, events: [EventInfo]) {
        let after = snapshot.messages.filter { $0.seq > userSeq }
        let nextUser = after.first { $0.role == "user" }
        let startMS = timestamp(userCreatedAt)
        let endMS = nextUser.map { timestamp($0.createdAt) }
        let events = threadEvents(in: snapshot).filter { event in
            let at = timestamp(event.at)
            return at >= startMS && (endMS == nil || at < (endMS ?? .infinity))
        }
        return (after, nextUser, events)
    }

    private static func appendProjection(_ previous: EventInfo, _ event: EventInfo) -> EventInfo {
        var next = event
        if event.type == "acp_message" {
            next.content = (previous.content ?? "") + (event.content ?? "")
        } else if next.content == nil {
            next.content = previous.content
        }
        if event.type == "acp_thought" {
            next.acpThought = (previous.acpThought ?? "") + (event.acpThought ?? "")
        } else if next.acpThought == nil {
            next.acpThought = previous.acpThought
        }
        if next.acpID == nil { next.acpID = previous.acpID }
        if next.acpState == nil { next.acpState = previous.acpState }
        if next.acpError == nil { next.acpError = previous.acpError }
        if next.acpOrigin == nil { next.acpOrigin = previous.acpOrigin }
        if next.acpTextRunID == nil { next.acpTextRunID = previous.acpTextRunID }
        if next.acpToolCalls.isEmpty { next.acpToolCalls = previous.acpToolCalls }
        if next.acpPermissions == nil { next.acpPermissions = previous.acpPermissions }
        return next
    }

    private static func compareEvents(_ lhs: EventInfo, _ rhs: EventInfo) -> Int {
        if lhs.seq != 0 && rhs.seq != 0 && lhs.sessionID == rhs.sessionID {
            return lhs.seq - rhs.seq
        }
        let timeA = timestamp(lhs.at)
        let timeB = timestamp(rhs.at)
        if timeA != timeB {
            return timeA < timeB ? -1 : 1
        }
        return lhs.seq - rhs.seq
    }

    private static func timestamp(_ value: String) -> TimeInterval {
        ISODate.parse(value)?.timeIntervalSince1970 ?? 0
    }

    private static func encodeCompactJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
