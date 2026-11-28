import Foundation

/// Pure snapshot-projection and agent-task context helpers mirroring desktop's
/// `transcript.ts`, `delegation.ts`, `question.ts`, and `sessionEvents.ts`.
nonisolated enum LiveVoiceContext {
    struct Snapshot: Sendable {
        var raw: [String: LiveVoiceJSON]
        var session: SessionInfo
        var messages: [MessageInfo]
        var events: [EventInfo]
        var latestEventSeq: Int
        var acpState: String?
        var acpError: String?
        var acpToolCalls: [ToolCallInfo]
        var acpPermissions: [PermissionInfo]
    }

    struct SessionInfo: Sendable {
        var id: String
        var title: String
        var status: String
        var error: String?
        var sourceType: String?
        var model: String?
        var agent: String?
        var cwd: String?
        var pendingSteerMessage: String?
    }

    struct MessageInfo: Sendable {
        var seq: Int
        var role: String
        var content: String
        var createdAt: String
        var voiceContexts: [(id: String, requestID: String)]
    }

    struct ToolCallInfo: Sendable {
        var id: String
        var title: String
        var kind: String
        var status: String
    }

    struct PermissionInfo: Sendable {
        var id: String
        var status: String
        var title: String?
        var origin: String?
        var sessionID: String?
        var turnStartedAt: String?
        var afterMessageSeq: Int?
        var questions: [LiveVoiceJSON]
        var questionTexts: [String]
    }

    struct EventInfo: Sendable {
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
        var acpThought: String?
        var acpTextRunID: String?
        var acpToolCalls: [ToolCallInfo]
        var acpPermissions: [PermissionInfo]?
        var roomSpeaker: String?
        var roomBotID: String?
        var roomText: String?
        var voiceCallID: String?
        var voiceRole: String?
        var voiceText: String?
        var voiceAt: String?
        var permission: PermissionInfo?
    }

    struct TaskUpdate: Equatable, Sendable {
        var state: String
        var text: String

        var isFinished: Bool {
            state == "completed" || state == "failed" || state == "cancelled" || state == "superseded"
        }
    }

    static func parseSnapshot(from wire: LiveVoiceJSON) -> Snapshot {
        let root = wire.objectValue ?? [:]
        let sessionObj = root["session"]?.objectValue ?? [:]
        let runtimeRef = sessionObj["runtime_ref"]?.objectValue
        let session = SessionInfo(
            id: sessionObj["id"]?.stringValue ?? "",
            title: sessionObj["title"]?.stringValue ?? "",
            status: sessionObj["status"]?.stringValue ?? "",
            error: sessionObj["error"]?.stringValue,
            sourceType: sessionObj["source_type"]?.stringValue,
            model: sessionObj["model"]?.stringValue,
            agent: runtimeRef?["agent"]?.stringValue,
            cwd: runtimeRef?["cwd"]?.stringValue,
            pendingSteerMessage: sessionObj["pending_steer_message"]?.stringValue
        )
        let messages = (root["messages"]?.arrayValue ?? []).compactMap(parseMessage)
        let events = coalesceSessionEvents((root["events"]?.arrayValue ?? []).compactMap(parseEvent))
        let toolCalls = (root["acp_tool_calls"]?.arrayValue ?? []).compactMap(parseToolCall)
        let permissions = (root["acp_permissions"]?.arrayValue ?? []).compactMap(parsePermission)
        return Snapshot(
            raw: root,
            session: session,
            messages: messages,
            events: events,
            latestEventSeq: root["latest_event_seq"]?.integer ?? 0,
            acpState: root["acp_state"]?.stringValue,
            acpError: root["acp_error"]?.stringValue,
            acpToolCalls: toolCalls,
            acpPermissions: permissions
        )
    }

    static func parseEvent(_ json: LiveVoiceJSON) -> EventInfo? {
        guard let obj = json.objectValue else { return nil }
        let acp = obj["acp"]?.objectValue
        let room = obj["room_message"]?.objectValue
        let voice = obj["voice"]?.objectValue
        let acpPerms = acp?["permissions"]?.arrayValue?.compactMap(parsePermission)
        return EventInfo(
            seq: obj["seq"]?.integer ?? 0,
            sessionID: obj["session_id"]?.stringValue ?? "",
            type: obj["type"]?.stringValue ?? "",
            content: obj["content"]?.stringValue,
            at: obj["at"]?.stringValue ?? "",
            projectionKey: obj["projection_key"]?.stringValue,
            projectionOp: obj["projection_op"]?.stringValue,
            acpID: acp?["id"]?.stringValue,
            acpState: acp?["state"]?.stringValue,
            acpError: acp?["error"]?.stringValue,
            acpOrigin: acp?["origin"]?.stringValue,
            acpThought: acp?["thought"]?.stringValue,
            acpTextRunID: acp?["text_run_id"]?.stringValue,
            acpToolCalls: (acp?["tool_calls"]?.arrayValue ?? []).compactMap(parseToolCall),
            acpPermissions: acpPerms,
            roomSpeaker: room?["speaker"]?.stringValue,
            roomBotID: room?["bot_id"]?.stringValue,
            roomText: room?["text"]?.stringValue,
            voiceCallID: voice?["call_id"]?.stringValue,
            voiceRole: voice?["role"]?.stringValue,
            voiceText: voice?["text"]?.stringValue,
            voiceAt: voice?["at"]?.stringValue,
            permission: obj["permission"].flatMap(parsePermission)
        )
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
            if let callID = event.voiceCallID, callID != activeCallID,
               let role = event.voiceRole, let text = event.voiceText {
                entries.append((role, text, event.voiceAt ?? event.at))
            }
        }
        entries.sort { parseTimestamp($0.at) < parseTimestamp($1.at) }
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

    static func agentRunning(in snapshot: Snapshot) -> Bool {
        snapshot.session.status == "running" || snapshot.acpState == "running" || snapshot.acpState == "starting"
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
            if snapshot.session.status == "interrupted" {
                return TaskUpdate(state: "cancelled", text: "The agent task was cancelled.")
            }
            if snapshot.session.status == "error" {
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
            let pendingPayload: [String: Any] = [
                "request_id": permission.id,
                "questions": permission.questions.map(\.foundationValue)
            ]
            let json = encodeCompactJSON(pendingPayload)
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
        let events = threadEvents(in: snapshot)
        guard let asked = events.last(where: { $0.type == "permission_request" && !($0.permission?.questions.isEmpty ?? true) }),
              let question = asked.permission
        else { return nil }
        let later = events.filter { $0.seq > asked.seq }
        let response = later.last { $0.type == "permission_response" && $0.permission?.id == question.id }
        if response?.permission?.status == "selected" || response?.permission?.origin == "user_input" {
            return nil
        }
        if later.contains(where: { $0.acpOrigin == "user_stop" }) {
            return nil
        }
        let answeredByMessage = snapshot.messages.contains { message in
            guard message.role == "user" else { return false }
            if let afterSeq = question.afterMessageSeq {
                return message.seq > afterSeq
            }
            return parseTimestamp(message.createdAt) > parseTimestamp(asked.at)
        }
        if answeredByMessage {
            return nil
        }
        var payload: [String: Any] = [
            "request_id": question.id,
            "session_id": question.sessionID ?? snapshot.session.id,
            "questions": question.questions.map(\.foundationValue),
            "status": response?.permission?.status ?? question.status
        ]
        if let startedAt = question.turnStartedAt {
            payload["turn_started_at"] = startedAt
        }
        if let response {
            payload["cancellation_origin"] = response.permission?.origin ?? "unknown"
        }
        let text = [
            "Unanswered conversational question (reference only). Interpret the raw user message in context; this is no approval or instruction to resume work.",
            encodeCompactJSON(payload),
            chatContext(for: snapshot)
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
        let startMS = parseTimestamp(userCreatedAt)
        let endMS = nextUser.map { parseTimestamp($0.createdAt) }
        let events = threadEvents(in: snapshot).filter { event in
            let at = parseTimestamp(event.at)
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
        let timeA = parseTimestamp(lhs.at)
        let timeB = parseTimestamp(rhs.at)
        if timeA != timeB {
            return timeA < timeB ? -1 : 1
        }
        return lhs.seq - rhs.seq
    }

    private static func parseMessage(_ json: LiveVoiceJSON) -> MessageInfo? {
        guard let obj = json.objectValue else { return nil }
        let blocks = obj["blocks"]?.arrayValue ?? []
        let contexts: [(String, String)] = blocks.compactMap { block in
            guard let b = block.objectValue,
                  b["type"]?.stringValue == "voice_context",
                  let id = b["id"]?.stringValue,
                  let requestID = b["request_id"]?.stringValue
            else { return nil }
            return (id, requestID)
        }
        return MessageInfo(
            seq: obj["seq"]?.integer ?? 0,
            role: obj["role"]?.stringValue ?? "",
            content: obj["content"]?.stringValue ?? "",
            createdAt: obj["created_at"]?.stringValue ?? "",
            voiceContexts: contexts
        )
    }

    private static func parseToolCall(_ json: LiveVoiceJSON) -> ToolCallInfo? {
        guard let obj = json.objectValue, let id = obj["id"]?.stringValue else { return nil }
        return ToolCallInfo(
            id: id,
            title: obj["title"]?.stringValue ?? "",
            kind: obj["kind"]?.stringValue ?? "",
            status: obj["status"]?.stringValue ?? ""
        )
    }

    private static func parsePermission(_ json: LiveVoiceJSON) -> PermissionInfo? {
        guard let obj = json.objectValue, let id = obj["id"]?.stringValue else { return nil }
        let questions = obj["questions"]?.arrayValue ?? []
        let texts = questions.compactMap { $0["question"]?.stringValue }
        return PermissionInfo(
            id: id,
            status: obj["status"]?.stringValue ?? "",
            title: obj["title"]?.stringValue,
            origin: obj["origin"]?.stringValue,
            sessionID: obj["session_id"]?.stringValue,
            turnStartedAt: obj["turn_started_at"]?.stringValue,
            afterMessageSeq: obj["after_message_seq"]?.integer,
            questions: questions,
            questionTexts: texts
        )
    }

    private static func parseTimestamp(_ value: String) -> TimeInterval {
        if let date = ISO8601DateFormatter.fractionalParser.date(from: value) {
            return date.timeIntervalSince1970
        }
        if let date = ISO8601DateFormatter.basicParser.date(from: value) {
            return date.timeIntervalSince1970
        }
        return 0
    }

    private static func encodeCompactJSON(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8)
        else { return "{}" }
        return string
    }
}

private extension ISO8601DateFormatter {
    nonisolated(unsafe) static let fractionalParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) static let basicParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

extension LiveVoiceJSON {
    nonisolated var objectValue: [String: LiveVoiceJSON]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    nonisolated var arrayValue: [LiveVoiceJSON]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    nonisolated var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }
}
