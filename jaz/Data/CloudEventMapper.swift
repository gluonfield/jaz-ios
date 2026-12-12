import Foundation

/// Maps raw Cloud turn events to the in-flight send stream.
enum CloudEventMapper {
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
            if valueField("text_run_id", in: event.payload) != nil { return .ignore }
            let delta = deltaText(from: event.payload)
            guard !delta.isEmpty else { return .ignore }
            return .emit(AgentStreamEvent(type: "delta", delta: delta, at: event.createdAt))

        case "thinking_delta":
            if valueField("text_run_id", in: event.payload) != nil { return .ignore }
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


}

/// Stateful per-turn stream tracker merging `tool_call`, `tool_delta`, and `tool_result`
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
