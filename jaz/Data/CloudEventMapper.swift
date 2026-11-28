import Foundation

/// Pure projection between Jaz Cloud v1 wire payloads (`/v1/threads`, `/v1/threads/{id}/events`,
/// `/v1/models`) and the native iOS domain types (`JazSession`, `SessionMessagesPayload`,
/// `SessionEvent`, `AgentStreamEvent`, `AgentSettings`).
enum CloudEventMapper {
    private static let defaultEfforts = ["low", "medium", "high", "xhigh"]

    // MARK: - Threads & Models

    struct MappedCloudAgentSettings: Sendable {
        var settings: AgentSettings
        var profileByModel: [String: String]
        var profileIDs: Set<String>
        var profileByAgent: [String: String]
    }

    static func inferAgent(
        runtimeAgent: String? = nil,
        modelProfileID: String? = nil,
        provider: String? = nil,
        model: String? = nil
    ) -> String {
        for candidate in [runtimeAgent, modelProfileID, provider] {
            if let resolved = canonicalAgentHint(candidate) {
                return resolved
            }
        }
        if let resolved = canonicalAgentHint(model) {
            return resolved
        }
        return "codex"
    }

    private static func canonicalAgentHint(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty
        else { return nil }
        if value.hasPrefix("acp:") {
            value = String(value.dropFirst(4))
        }
        if value.contains("claude") || value.contains("anthropic") || value.contains("bedrock") {
            return "claude"
        }
        if value.contains("antigravity") || value.contains("gemini") || value.contains("vertex") || value.contains("google") {
            return "antigravity"
        }
        if value.contains("grok") || value.contains("xai") {
            return "grok"
        }
        if value.contains("opencode") {
            return "opencode"
        }
        if value.contains("codex") || value.contains("openai") || value.contains("gpt") || value.hasPrefix("o1") || value.hasPrefix("o3") || value.hasPrefix("o4") {
            return "codex"
        }
        return nil
    }

    static func session(from thread: CloudThread) -> JazSession {
        let normalizedStatus = normalizeThreadStatus(thread.status)
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let createdAt = (thread.createdAt?.isEmpty == false ? thread.createdAt : nil) ?? thread.updatedAt
        let parsedRef = thread.parsedRuntimeRef
        let inferredAgent = inferAgent(
            runtimeAgent: parsedRef?.agent,
            modelProfileID: thread.modelProfileID,
            provider: nil,
            model: thread.model
        )
        return JazSession(
            id: thread.id,
            slug: thread.id,
            title: title.isEmpty ? nil : title,
            parentID: nil,
            status: normalizedStatus,
            error: nil,
            archived: thread.effectiveArchived,
            pinned: thread.effectivePinned,
            unread: thread.effectiveUnread,
            runtime: "acp",
            runtimeRef: RuntimeRef(
                type: parsedRef?.type.trimmed.nilIfEmpty ?? "acp",
                agent: inferredAgent,
                sessionID: parsedRef?.sessionID?.trimmed.nilIfEmpty ?? thread.id,
                cwd: parsedRef?.cwd?.trimmed.nilIfEmpty,
                projectPath: parsedRef?.projectPath?.trimmed.nilIfEmpty
            ),
            modelProvider: thread.modelProfileID?.isEmpty == false ? thread.modelProfileID : nil,
            model: thread.model?.isEmpty == false ? thread.model : nil,
            reasoningEffort: thread.reasoningEffort?.isEmpty == false ? thread.reasoningEffort : nil,
            usage: nil,
            queuedMessages: nil,
            createdAt: createdAt,
            completedAt: nil,
            updatedAt: thread.updatedAt,
            lastAttentionAt: thread.lastAttentionAt?.trimmed.nilIfEmpty ?? thread.updatedAt,
            sourceType: thread.sourceType?.isEmpty == false ? thread.sourceType : nil,
            spaceID: thread.spaceID,
            visibility: thread.visibility,
            runID: thread.runID?.trimmed.nilIfEmpty
        )
    }

    static func agentSettings(from profiles: [CloudModelProfile]) -> MappedCloudAgentSettings {
        var acpMap: [String: ACPAgentSettings] = [:]
        var acpOptionsMap: [String: ACPOptions] = [:]
        var orderedAgents: [String] = []
        var profileByModel: [String: String] = [:]
        var profileIDs: Set<String> = []
        var profileByAgent: [String: String] = [:]

        for profile in profiles {
            let profileID = profile.profileID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !profileID.isEmpty, acpMap[profileID] == nil else { continue }
            profileIDs.insert(profileID)
            orderedAgents.append(profileID)

            let logoAgent = inferAgent(
                runtimeAgent: profile.agent,
                modelProfileID: profileID,
                provider: profile.provider,
                model: profile.defaultModel
            )
            if profileByAgent[logoAgent] == nil {
                profileByAgent[logoAgent] = profileID
            }

            let trimmedDisplayName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedDisplayName.isEmpty
                ? AgentCatalog.visual(for: logoAgent).displayName
                : trimmedDisplayName

            let profileExplicitNoReasoning = profile.defaultEffort != nil
                && (profile.defaultEffort?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
            let profileDefaultEffort = profile.defaultEffort?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let profileDefaultModel = profile.defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            let rawEntries = profile.models ?? []
            let candidates: [CloudModelEntry] = rawEntries.isEmpty
                ? (profileDefaultModel.map { [CloudModelEntry(value: $0)] } ?? [])
                : rawEntries

            var entries: [ModelCatalogEntry] = []
            var seenModels: Set<String> = []
            var profileEfforts: [String] = []
            var seenEfforts: Set<String> = []
            var hadExplicitReasoning = false

            for candidate in candidates {
                let modelValue = candidate.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !modelValue.isEmpty, seenModels.insert(modelValue).inserted else { continue }
                if profileByModel[modelValue] == nil {
                    profileByModel[modelValue] = profileID
                }
                let reasoning: ModelReasoningCapabilities
                if let serverReasoning = candidate.reasoning {
                    hadExplicitReasoning = true
                    reasoning = serverReasoning
                    for effort in serverReasoning.efforts ?? [] where seenEfforts.insert(effort).inserted {
                        profileEfforts.append(effort)
                    }
                } else if profileExplicitNoReasoning {
                    hadExplicitReasoning = true
                    reasoning = ModelReasoningCapabilities(
                        status: .ready,
                        scope: .agent,
                        efforts: [],
                        defaultEffort: nil,
                        mandatory: nil,
                        automatic: nil
                    )
                } else {
                    reasoning = ModelReasoningCapabilities(
                        status: .ready,
                        scope: .agent,
                        efforts: defaultEfforts,
                        defaultEffort: profileDefaultEffort ?? "high",
                        mandatory: nil,
                        automatic: nil
                    )
                }
                entries.append(ModelCatalogEntry(
                    value: modelValue,
                    label: candidate.label,
                    aliases: candidate.aliases,
                    contextLength: candidate.contextLength,
                    openRouterID: candidate.openRouterID,
                    reasoning: reasoning
                ))
            }

            let resolvedDefaultModel = profileDefaultModel ?? entries.first?.value
            let resolvedDefaultEffort = profileDefaultEffort
                ?? entries.first(where: { $0.value == resolvedDefaultModel })?.reasoning.defaultEffort?.trimmed.nilIfEmpty
                ?? (hadExplicitReasoning ? nil : "high")

            let optionEffortValues = hadExplicitReasoning ? profileEfforts : defaultEfforts
            let effortOptions = optionEffortValues.map {
                ReasoningEffortOption(value: $0, label: NewChatModelCatalog.reasoningLabel(for: $0))
            }

            acpMap[profileID] = ACPAgentSettings(
                enabled: true,
                command: nil,
                model: resolvedDefaultModel,
                reasoningEffort: resolvedDefaultEffort,
                displayName: displayName,
                logoAgent: logoAgent
            )
            acpOptionsMap[profileID] = ACPOptions(
                reasoningEfforts: effortOptions.isEmpty ? nil : effortOptions,
                models: entries
            )
        }

        let settings = AgentSettings(
            native: nil,
            providers: nil,
            acp: acpMap,
            agents: orderedAgents,
            acpOptions: acpOptionsMap
        )
        return MappedCloudAgentSettings(
            settings: settings,
            profileByModel: profileByModel,
            profileIDs: profileIDs,
            profileByAgent: profileByAgent
        )
    }

    /// Normalizes a canonical `GET /v1/threads/{id}/messages` payload from Jaz Cloud
    /// so bot threads (which Cloud stores as `assistant` messages without `room_message`
    /// events) render identically in `BotChatBuilder` to Local bot chats.
    static func normalizeMessagesPayload(_ payload: SessionMessagesPayload) -> SessionMessagesPayload {
        var normalized = payload
        normalized.session.status = normalizeThreadStatus(payload.session.status)

        guard payload.session.sourceType == "bot" else {
            return normalized
        }
        let existingEvents = payload.events ?? []
        if existingEvents.contains(where: { $0.roomMessage != nil }) {
            return normalized
        }
        let botName = payload.session.title?.trimmed.nilIfEmpty ?? "Bot"
        let botID = payload.session.id
        var projectedEvents = existingEvents
        for message in payload.messages ?? [] where message.role == "assistant" {
            let text = message.displayText.trimmed
            guard !text.isEmpty else { continue }
            projectedEvents.append(SessionEvent(
                seq: message.seq,
                sessionID: payload.session.id,
                type: "room_message",
                content: nil,
                acp: nil,
                plan: nil,
                permission: nil,
                presentation: nil,
                at: message.createdAt,
                roomMessage: RoomMessageEvent(
                    speaker: "bot",
                    botID: botID,
                    name: botName,
                    text: text,
                    attachments: nil
                )
            ))
        }
        normalized.events = projectedEvents
        return normalized
    }

    /// Normalizes a `SessionEvent` emitted by Jaz Cloud's `GET /v1/threads/{id}/events?format=session`
    /// so live assistant streaming text and user-message outbox settlement match Local SSE behavior.
    static func normalizeStreamedSessionEvent(_ event: SessionEvent, threadID: String) -> SessionEvent? {
        if event.type == "user_message" {
            return SessionEvent(
                seq: event.seq,
                sessionID: threadID,
                type: "session",
                content: nil,
                acp: nil,
                plan: nil,
                permission: nil,
                presentation: nil,
                at: event.at
            )
        }
        if event.type == "acp",
           event.content?.isEmpty != false,
           let assistant = event.acp?.assistant,
           !assistant.isEmpty {
            var normalized = event
            normalized.content = assistant
            if normalized.projectionKey == nil {
                normalized.projectionKey = "acp_text:\(threadID):live"
                normalized.projectionOp = "replace"
            }
            return normalized
        }
        return event
    }

    static func normalizeThreadStatus(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "queued", "running", "starting":
            "running"
        case "failed", "error":
            "error"
        case "interrupted", "cancelled", "canceled":
            "interrupted"
        default:
            "idle"
        }
    }

    // MARK: - SSE Parsing (`?once=1` snapshot replay)

    static func parseSSEEvents(from data: Data) -> [CloudSessionEvent] {
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return []
        }
        let decoder = JSONDecoder()
        var events: [CloudSessionEvent] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.hasPrefix("data:") else { continue }
            var jsonPart = String(line.dropFirst(5))
            if jsonPart.hasPrefix(" ") {
                jsonPart.removeFirst()
            }
            guard let lineData = jsonPart.data(using: .utf8),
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
        var latestSeq = thread.lastSeq ?? 0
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
                    blocks: [block],
                    createdAt: event.createdAt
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
            hasEarlier: false,
            beforeMessageSeq: nil,
            beforeEventSeq: nil,
            historyRevision: nil,
            latestEventSeq: latestSeq > 0 ? latestSeq : nil
        )
    }

    // MARK: - Live Event Stream Projection (`SessionEvent`)

    static func projectLiveEvent(
        _ event: CloudSessionEvent,
        threadID: String,
        tracker: inout CloudToolTracker
    ) -> SessionEvent? {
        switch event.type {
        case "user_message":
            return SessionEvent(
                seq: event.seq,
                sessionID: threadID,
                type: "session",
                content: nil,
                acp: nil,
                plan: nil,
                permission: nil,
                presentation: nil,
                at: event.createdAt
            )

        case "thinking_delta":
            let delta = deltaText(from: event.payload)
            guard !delta.isEmpty else { return nil }
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp_thought",
                state: "running",
                thought: delta,
                at: event.createdAt
            )

        case "tool_call":
            let call = tracker.handleCall(event)
            return makeACPEvent(threadID: threadID, title: nil, seq: event.seq, type: "acp_tool", state: "running", toolCalls: [call], at: event.createdAt)

        case "tool_delta":
            guard let call = tracker.handleDelta(event) else { return nil }
            return makeACPEvent(threadID: threadID, title: nil, seq: event.seq, type: "acp_tool", state: "running", toolCalls: [call], at: event.createdAt)

        case "tool_result":
            let call = tracker.handleResult(event)
            return makeACPEvent(threadID: threadID, title: nil, seq: event.seq, type: "acp_tool", state: "running", toolCalls: [call], at: event.createdAt)

        case "assistant_delta":
            let delta = deltaText(from: event.payload)
            guard !delta.isEmpty else { return nil }
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp_message",
                content: delta,
                state: "running",
                assistant: delta,
                at: event.createdAt
            )

        case "turn_completed":
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp",
                state: "idle",
                stopReason: "end_turn",
                at: event.createdAt
            )

        case "turn_interrupted":
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp",
                state: "interrupted",
                error: stringField("error", in: event.payload),
                at: event.createdAt
            )

        case "turn_failed":
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp",
                state: "failed",
                error: stringField("error", in: event.payload) ?? "Turn failed",
                at: event.createdAt
            )

        case "plugin_revoked":
            let message = stringField("message", in: event.payload)
            return makeACPEvent(
                threadID: threadID,
                title: nil,
                seq: event.seq,
                type: "acp",
                state: "interrupted",
                error: message,
                at: event.createdAt
            )

        default:
            return nil
        }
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
                agent: "codex",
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
