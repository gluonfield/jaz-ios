import Foundation

/// Pure projection between Jaz Cloud v1 wire payloads (`/v1/threads`, `/v1/threads/{id}/events`,
/// `/v1/models`) and the native iOS domain types (`JazSession`, `SessionMessagesPayload`,
/// `SessionEvent`, `AgentStreamEvent`, `AgentSettings`).
enum CloudEventMapper {
    // MARK: - SSE Parsing (`?once=1` snapshot replay)

    static func parseSSEEvents(from data: Data) -> [CloudSessionEvent] {
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return []
        }
        let decoder = JSONDecoder()
        var events: [CloudSessionEvent] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let jsonPart = sseDataPayload(from: String(rawLine)),
                  let lineData = jsonPart.data(using: .utf8),
                  let event = try? decoder.decode(CloudSessionEvent.self, from: lineData)
            else { continue }
            events.append(event)
        }
        if !events.isEmpty {
            return events
        }
        if let decoded = try? decoder.decode([CloudSessionEvent].self, from: data) {
            return decoded
        }
        struct Wrapper: Decodable {
            var events: [CloudSessionEvent]?
        }
        if let wrapped = try? decoder.decode(Wrapper.self, from: data) {
            return wrapped.events ?? []
        }
        return []
    }

    // MARK: - Snapshot Projection

    static func projectSnapshot(
        thread: CloudThread,
        events rawEvents: [CloudSessionEvent]
    ) -> SessionMessagesPayload {
        let sorted = rawEvents.sorted { lhs, rhs in
            if lhs.seq != rhs.seq { return lhs.seq < rhs.seq }
            return lhs.createdAt < rhs.createdAt
        }
        var session = self.session(from: thread)
        var messages: [ChatMessage] = []
        var projectedEvents: [SessionEvent] = []
        var toolTracker = CloudToolTracker()
        var lastError: String?
        var latestSeq = 0
        var lastTerminalState: String?

        // Bot threads render assistant replies via `room_message` events in `BotChatBuilder`.
        let isBot = thread.isBotThread
        let botName = thread.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Bot" : thread.title
        let botID = thread.sourceID?.isEmpty == false ? thread.sourceID : thread.id
        var pendingBotReply = ""
        var pendingBotSeq: Int?
        var pendingBotAt = ""

        func flushBotReply() {
            let trimmed = pendingBotReply.trimmingCharacters(in: .whitespacesAndNewlines)
            defer {
                pendingBotReply = ""
                pendingBotSeq = nil
                pendingBotAt = ""
            }
            guard isBot, !trimmed.isEmpty else { return }
            projectedEvents.append(SessionEvent(
                seq: pendingBotSeq,
                sessionID: thread.id,
                type: "room_message",
                content: nil,
                acp: nil,
                plan: nil,
                permission: nil,
                presentation: nil,
                at: pendingBotAt,
                roomMessage: RoomMessageEvent(
                    speaker: "bot",
                    botID: botID,
                    name: botName,
                    text: trimmed,
                    attachments: nil
                )
            ))
        }

        for event in sorted {
            if event.seq > latestSeq {
                latestSeq = event.seq
            }
            switch event.type {
            case "user_message":
                flushBotReply()
                lastTerminalState = nil
                let text = userMessageText(from: event.payload)
                let block = MessageBlock(
                    type: "text",
                    text: text,
                    id: "cloud-user-\(event.seq)",
                    name: nil,
                    uri: nil,
                    mimeType: nil,
                    size: nil,
                    serverPath: nil,
                    inputJSON: nil,
                    result: nil
                )
                messages.append(ChatMessage(
                    seq: event.seq,
                    role: "user",
                    content: text,
                    reasoning: nil,
                    blocks: replyBlocks(from: event.payload) + [block],
                    createdAt: event.createdAt,
                    clientMessageID: stringField("client_message_id", in: event.payload)
                ))

            case "thinking_delta":
                let delta = deltaText(from: event.payload)
                guard !delta.isEmpty else { continue }
                projectedEvents.append(makeACPEvent(
                    threadID: thread.id,
                    title: thread.title,
                    seq: event.seq,
                    type: "acp_thought",
                    state: "running",
                    thought: delta,
                    at: event.createdAt
                ))

            case "tool_call":
                let call = toolTracker.handleCall(event)
                projectedEvents.append(makeACPEvent(
                    threadID: thread.id,
                    title: thread.title,
                    seq: event.seq,
                    type: "acp_tool",
                    state: "running",
                    toolCalls: [call],
                    at: event.createdAt
                ))

            case "tool_delta":
                if let call = toolTracker.handleDelta(event) {
                    projectedEvents.append(makeACPEvent(
                        threadID: thread.id,
                        title: thread.title,
                        seq: event.seq,
                        type: "acp_tool",
                        state: "running",
                        toolCalls: [call],
                        at: event.createdAt
                    ))
                }

            case "tool_result":
                let call = toolTracker.handleResult(event)
                projectedEvents.append(makeACPEvent(
                    threadID: thread.id,
                    title: thread.title,
                    seq: event.seq,
                    type: "acp_tool",
                    state: "running",
                    toolCalls: [call],
                    at: event.createdAt
                ))

            case "assistant_delta":
                let delta = deltaText(from: event.payload)
                guard !delta.isEmpty else { continue }
                if isBot {
                    pendingBotReply += delta
                    pendingBotSeq = event.seq
                    if pendingBotAt.isEmpty {
                        pendingBotAt = event.createdAt
                    }
                } else {
                    projectedEvents.append(makeACPEvent(
                        threadID: thread.id,
                        title: thread.title,
                        seq: event.seq,
                        type: "acp_message",
                        content: delta,
                        state: "running",
                        assistant: delta,
                        at: event.createdAt
                    ))
                }

            case "turn_completed":
                flushBotReply()
                lastTerminalState = "idle"
                lastError = nil

            case "turn_interrupted":
                flushBotReply()
                lastTerminalState = "interrupted"
                if let err = stringField("error", in: event.payload) {
                    lastError = err
                }

            case "turn_failed":
                flushBotReply()
                lastTerminalState = "failed"
                lastError = stringField("error", in: event.payload) ?? "Turn failed"

            case "plugin_revoked":
                if let message = stringField("message", in: event.payload) {
                    projectedEvents.append(makeACPEvent(
                        threadID: thread.id,
                        title: thread.title,
                        seq: event.seq,
                        type: "acp_message",
                        content: message,
                        state: "interrupted",
                        assistant: message,
                        at: event.createdAt
                    ))
                }

            default:
                continue
            }
        }

        flushBotReply()

        let acpState: String
        if session.status == "running" {
            acpState = "running"
        } else if let lastTerminalState {
            acpState = lastTerminalState
        } else if session.status == "error" {
            acpState = "failed"
        } else if session.status == "interrupted" {
            acpState = "interrupted"
        } else {
            acpState = "idle"
        }

        if let lastError, session.status == "error" || acpState == "failed" {
            session.error = lastError
        }

        return SessionMessagesPayload(
            session: session,
            messages: messages,
            activity: [],
            events: projectedEvents,
            acpMeta: nil,
            acpState: acpState,
            acpActiveOperation: nil,
            acpAssistant: nil,
            acpThought: nil,
            acpModes: nil,
            acpPlan: nil,
            acpToolCalls: nil,
            acpPermissions: nil,
            acpError: lastError,
            acpChildren: nil,
            hasEarlier: nil,
            beforeMessageSeq: nil,
            beforeEventSeq: nil,
            historyRevision: nil,
            latestEventSeq: latestSeq,
            serverHead: max(thread.effectiveLastSeq ?? 0, latestSeq),
            replayCursor: latestSeq
        )
    }

    // MARK: - Live Send Stream Projection (`AgentStreamEvent`)

    enum AgentStreamAction: Sendable {
        case emit(AgentStreamEvent)
        case finish
        case emitAndFinish(AgentStreamEvent)
        case ignore
    }

    static func projectAgentStreamEvent(
        _ event: CloudSessionEvent,
        tracker: inout CloudToolTracker
    ) -> AgentStreamAction {
        switch event.type {
        case "assistant_delta":
            let delta = deltaText(from: event.payload)
            guard !delta.isEmpty else { return .ignore }
            return .emit(AgentStreamEvent(type: "delta", delta: delta, at: event.createdAt))

        case "thinking_delta":
            let delta = deltaText(from: event.payload)
            guard !delta.isEmpty else { return .ignore }
            return .emit(AgentStreamEvent(type: "reasoning", reasoning: delta, at: event.createdAt))

        case "tool_call":
            let call = tracker.handleCall(event)
            let name = call.title ?? call.toolName ?? "tool"
            let args = call.rawInput?.text ?? "{}"
            return .emit(AgentStreamEvent(
                type: "tool_call",
                toolCall: ToolCallJSON(id: call.id, type: "function", function: ToolCallFunction(name: name, arguments: args)),
                toolName: name,
                at: event.createdAt
            ))

        case "tool_delta":
            _ = tracker.handleDelta(event)
            return .ignore

        case "tool_result":
            let call = tracker.handleResult(event)
            let outputText = call.content?.compactMap(\.text).joined(separator: "\n") ?? ""
            return .emit(AgentStreamEvent(
                type: "tool_result",
                toolName: call.title ?? call.toolName ?? "tool",
                result: outputText,
                at: event.createdAt
            ))

        case "turn_completed", "turn_interrupted":
            return .finish

        case "turn_failed":
            let message = stringField("error", in: event.payload) ?? "Turn failed"
            return .emitAndFinish(AgentStreamEvent(type: "error", error: message, at: event.createdAt))

        default:
            return .ignore
        }
    }

    // MARK: - Helpers

    private static func makeACPEvent(
        threadID: String,
        title: String?,
        agent: String = "codex",
        seq: Int,
        type: String,
        content: String? = nil,
        state: String,
        stopReason: String? = nil,
        assistant: String? = nil,
        thought: String? = nil,
        error: String? = nil,
        toolCalls: [ACPToolCall]? = nil,
        at: String
    ) -> SessionEvent {
        SessionEvent(
            seq: seq,
            sessionID: threadID,
            type: type,
            content: content,
            acp: ACPEvent(
                id: threadID,
                slug: threadID,
                title: title?.isEmpty == false ? title : nil,
                parentID: nil,
                agent: agent,
                sessionID: threadID,
                state: state,
                stopReason: stopReason,
                assistant: assistant,
                thought: thought,
                error: error,
                modes: nil,
                plan: nil,
                toolCalls: toolCalls,
                permissions: nil
            ),
            plan: nil,
            permission: nil,
            presentation: nil,
            at: at
        )
    }

    fileprivate static func stringField(_ key: String, in payload: JSONValue) -> String? {
        guard case let .object(dict) = payload,
              case let .string(value) = dict[key]
        else { return nil }
        return value
    }

    fileprivate static func valueField(_ key: String, in payload: JSONValue) -> JSONValue? {
        guard case let .object(dict) = payload else { return nil }
        return dict[key]
    }

    private static func deltaText(from payload: JSONValue) -> String {
        stringField("delta", in: payload) ?? stringField("text", in: payload) ?? ""
    }

    private static func replyBlocks(from payload: JSONValue) -> [MessageBlock] {
        guard case let .object(fields) = payload, case let .array(contexts) = fields["contexts"] else { return [] }
        return contexts.compactMap(MessageReply.init(context:)).map(\.block)
    }

    private static func userMessageText(from payload: JSONValue) -> String {
        if let original = stringField("original_text", in: payload), !original.isEmpty {
            return original
        }
        return stringField("text", in: payload) ?? ""
    }
}

/// Stateful per-stream/snapshot tracker merging `tool_call`, `tool_delta`, and `tool_result`
/// into coherent `ACPToolCall` records keyed by `call_id`.
struct CloudToolTracker: Sendable {
    private var calls: [String: ACPToolCall] = [:]
    private var deltas: [String: String] = [:]

    mutating func handleCall(_ event: CloudSessionEvent) -> ACPToolCall {
        let callID = CloudEventMapper.stringField("call_id", in: event.payload) ?? "call-\(event.seq)"
        let tool = CloudEventMapper.stringField("tool", in: event.payload) ?? "tool"
        let title = CloudEventMapper.stringField("title", in: event.payload) ?? tool
        let status = normalizeToolStatus(CloudEventMapper.stringField("status", in: event.payload) ?? "running")
        let arguments = CloudEventMapper.valueField("arguments", in: event.payload)
        let call = ACPToolCall(
            id: callID,
            title: title,
            status: status,
            kind: mapToolKind(tool),
            toolName: tool,
            content: nil,
            locations: nil,
            rawInput: arguments,
            rawOutput: nil,
            runtime: nil,
            startedAt: event.createdAt,
            updatedAt: event.createdAt
        )
        calls[callID] = call
        return call
    }

    mutating func handleDelta(_ event: CloudSessionEvent) -> ACPToolCall? {
        guard let callID = CloudEventMapper.stringField("call_id", in: event.payload),
              !callID.isEmpty,
              let chunk = CloudEventMapper.stringField("delta", in: event.payload),
              !chunk.isEmpty
        else { return nil }
        deltas[callID, default: ""] += chunk
        var call = calls[callID] ?? ACPToolCall(
            id: callID,
            title: "Tool",
            status: "in_progress",
            startedAt: event.createdAt,
            updatedAt: event.createdAt
        )
        call.status = "in_progress"
        call.content = [ACPToolContent(type: "text", text: deltas[callID])]
        call.updatedAt = event.createdAt
        calls[callID] = call
        return call
    }

    mutating func handleResult(_ event: CloudSessionEvent) -> ACPToolCall {
        let callID = CloudEventMapper.stringField("call_id", in: event.payload) ?? "call-\(event.seq)"
        let tool = CloudEventMapper.stringField("tool", in: event.payload)
        let status = normalizeToolStatus(CloudEventMapper.stringField("status", in: event.payload) ?? "completed")
        let output = CloudEventMapper.stringField("output", in: event.payload) ?? ""
        let error = CloudEventMapper.stringField("error", in: event.payload) ?? ""
        let accumulated = deltas[callID] ?? ""

        let combinedOutput: String
        if !output.isEmpty && !error.isEmpty {
            combinedOutput = "\(output)\n\(error)"
        } else if !output.isEmpty {
            combinedOutput = output
        } else if !error.isEmpty {
            combinedOutput = error
        } else {
            combinedOutput = accumulated
        }

        var call = calls[callID] ?? ACPToolCall(
            id: callID,
            title: tool ?? "Tool",
            status: status,
            kind: tool.map(mapToolKind),
            toolName: tool,
            startedAt: event.createdAt,
            updatedAt: event.createdAt
        )
        call.status = status
        if let tool, call.toolName == nil {
            call.toolName = tool
            call.kind = mapToolKind(tool)
        }
        if !combinedOutput.isEmpty {
            call.content = [ACPToolContent(type: "text", text: combinedOutput)]
            call.rawOutput = .string(combinedOutput)
        }
        call.updatedAt = event.createdAt
        calls[callID] = call
        return call
    }

    private func normalizeToolStatus(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "in_progress", "inprogress":
            "in_progress"
        case "failed", "error", "declined":
            "failed"
        default:
            "completed"
        }
    }

    private func mapToolKind(_ tool: String) -> String {
        switch tool.lowercased() {
        case "commandexecution": "execute"
        case "websearch": "search"
        case "filechange": "edit"
        default: "other"
        }
    }
}

/// The part of a thread's events that answers one sent message. The stream
/// replays what the thread did before, and a message sent to a busy thread
/// waits its turn, so the reply begins only at the message's own record.
/// Ending on an earlier turn's close would call the send finished before
/// the thread had recorded its message.
nonisolated struct CloudReplyWindow: Sendable {
    /// The turn the message started, once known.
    private var epoch: Int
    /// The turn waiting to start, as the server named it.
    private let turnID: String?
    private let text: String
    /// The send repeated one already answered, which has no reply to follow.
    let isOver: Bool

    init(turn: CloudTurn?, replayed: Bool, text: String) {
        epoch = turn?.turnEpoch ?? 0
        turnID = turn?.id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        isOver = replayed && ["completed", "failed", "interrupted", "canceled", "cancelled"].contains(turn?.status ?? "")
    }

    /// Whether `event` belongs to the reply. The message's own record opens
    /// a reply whose turn was not known when it was sent.
    mutating func includes(_ event: CloudSessionEvent) -> Bool {
        guard epoch == 0 else {
            return event.turnEpoch == 0 || event.turnEpoch >= epoch
        }
        guard event.type == "user_message", isOwnMessage(event) else { return false }
        epoch = event.turnEpoch
        return true
    }

    private func isOwnMessage(_ event: CloudSessionEvent) -> Bool {
        guard case let .object(payload) = event.payload else { return false }
        if let turnID, case let .string(recorded) = payload["turn_id"] {
            return recorded == turnID
        }
        guard case let .string(recorded) = payload["text"] else { return false }
        return recorded.trimmingCharacters(in: .whitespacesAndNewlines) == text
    }
}

/// The words Jaz Cloud is sent for a message of files alone, which its
/// thread then stores as the message's text.
nonisolated enum CloudAttachmentNote {
    private static let opening = "Attached "

    static func text(fileCount: Int, paths: [String]) -> String {
        if paths.isEmpty {
            return opening + (fileCount == 1 ? "a file" : "\(fileCount) files") + "."
        }
        return opening + "files: " + paths.map { "/workspace/\($0)" }.joined(separator: ", ")
    }

    static func isNote(_ text: String) -> Bool {
        text.hasPrefix(opening)
    }
}
