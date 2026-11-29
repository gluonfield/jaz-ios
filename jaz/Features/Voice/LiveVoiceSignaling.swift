import Foundation

@MainActor
protocol LiveVoicePeerTransport: AnyObject {
    var onDataChannelMessage: ((String) -> Void)? { get set }
    var onDataChannelClose: (() -> Void)? { get set }
    var onConnectionFailed: ((String) -> Void)? { get set }
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)? { get set }
    var onMicrophoneStarted: (() -> Void)? { get set }
    var onAudioEvent: ((_ stage: String, _ detail: String) -> Void)? { get set }
    var onAudioInterruption: ((Bool) -> Void)? { get set }
    var startupTrace: LiveVoiceTrace? { get set }

    var isDataChannelOpen: Bool { get }

    /// Starts capture while the recording intent still has control.
    func prepareAudio() async throws

    /// Prepares the audio track, optional data channel, and SDP offer with ICE candidates.
    func createOffer(withDataChannel: Bool) async throws -> String

    func setRemoteAnswer(_ sdp: String) async throws
    func sendDataChannelMessage(_ text: String) throws
    func setMicrophoneMuted(_ muted: Bool)
    func setMicrophoneGated(_ gated: Bool)
    func setSpeakerMuted(_ muted: Bool)
    func noteBargeInStarted()
    func consumeBargeInOverlapMS() -> Double?
    /// Returns outstanding microphone cleanup when capture has yet to attach to WebRTC.
    @discardableResult func close() -> Task<Void, Never>?
}

nonisolated struct LiveVoiceConnectMetadata: Equatable, Sendable {
    var provider: LiveVoiceProvider
    var voice: String?
}

@MainActor
protocol LiveVoiceSignaling: AnyObject {
    func start(
        sessionID: String,
        sdp: String,
        context: String,
        beforeRemoteAnswer: (@MainActor () async throws -> Void)?
    ) async throws
    func append(text: String, speak: Bool, delegationID: String?, sourceSeq: Int?)
    func end()
    func dispose()
}

extension LiveVoiceSignaling {
    func start(sessionID: String, sdp: String, context: String) async throws {
        try await start(sessionID: sessionID, sdp: sdp, context: context, beforeRemoteAnswer: nil)
    }
}

typealias LiveVoiceTrace = @MainActor (_ stage: String, _ detail: LiveVoiceTraceDetail) -> Void

@MainActor
func traceVoiceServerTiming(_ response: HTTPURLResponse, trace: LiveVoiceTrace) {
    guard let header = response.value(forHTTPHeaderField: "Server-Timing") else { return }
    let metrics = Set(["voice_settings", "voice_context", "voice_auth", "voice_upstream", "voice_connect"])
    for item in header.split(separator: ",") {
        let fields = item.split(separator: ";").map { String($0).trimmed }
        guard let metric = fields.first, metrics.contains(metric),
              let value = fields.dropFirst().first(where: { $0.hasPrefix("dur=") }),
              let duration = Double(value.dropFirst(4)), duration.isFinite, duration >= 0
        else { continue }
        trace("server_\(metric)", LiveVoiceTraceDetail(detail: "\(duration) ms"))
    }
}

nonisolated struct LiveVoiceTraceDetail: Sendable {
    var requestID: String?
    var userTurnID: String?
    var eventID: String?
    var sourceSeq: Int?
    var providerStartMS: Double?
    var providerEndMS: Double?
    var detail: String?

    init(
        requestID: String? = nil,
        userTurnID: String? = nil,
        eventID: String? = nil,
        sourceSeq: Int? = nil,
        providerStartMS: Double? = nil,
        providerEndMS: Double? = nil,
        detail: String? = nil
    ) {
        self.requestID = requestID
        self.userTurnID = userTurnID
        self.eventID = eventID
        self.sourceSeq = sourceSeq
        self.providerStartMS = providerStartMS
        self.providerEndMS = providerEndMS
        self.detail = detail
    }
}

nonisolated enum LiveVoiceProviderSwitchError: LocalizedError, Equatable, Sendable {
    case switchedToClaude

    var errorDescription: String? {
        "Voice provider changed to Claude. Start voice again."
    }
}

/// Signaling adapter for OpenAI Account (`openai`) and OpenAI API (`openai-api-key`).
@MainActor
final class OpenAIVoiceSignaling: LiveVoiceSignaling {
    private struct InFlightAppend {
        let event: LiveVoiceContextEvent
        let sourceSeq: Int?
    }

    private let peer: any LiveVoicePeerTransport
    private let client: APIClient
    private var provider: LiveVoiceProvider
    private let expectedBotName: String?
    private let onConnectMetadata: ((LiveVoiceConnectMetadata) -> Void)?
    private let onEvent: (LiveVoiceEvent) -> Void
    private let trace: LiveVoiceTrace
    private var appends: [String: [InFlightAppend]] = [:]
    private var appendTimers: [String: Task<Void, Never>] = [:]
    private var ready = false
    private var ending = false
    private var closed = false
    private var closeTimer: Task<Void, Never>?

    init(
        peer: any LiveVoicePeerTransport,
        client: APIClient,
        provider: LiveVoiceProvider,
        expectedBotName: String?,
        onConnectMetadata: ((LiveVoiceConnectMetadata) -> Void)? = nil,
        onEvent: @escaping (LiveVoiceEvent) -> Void,
        trace: @escaping LiveVoiceTrace
    ) {
        self.peer = peer
        self.client = client
        self.provider = provider
        self.expectedBotName = expectedBotName
        self.onConnectMetadata = onConnectMetadata
        self.onEvent = onEvent
        self.trace = trace

        peer.onDataChannelMessage = { [weak self] text in
            self?.handleDataChannelMessage(text)
        }
        peer.onDataChannelClose = { [weak self] in
            self?.handleDataChannelClose()
        }
    }

    func start(
        sessionID: String,
        sdp: String,
        context: String,
        beforeRemoteAnswer: (@MainActor () async throws -> Void)? = nil
    ) async throws {
        struct ConnectRequest: Encodable {
            let session_id: String
            let sdp: String
            let context: String
            let client_provider: String
        }
        struct ConnectResponse: Decodable {
            let provider: String?
            let voice: String?
            let sdp: String?
        }

        var headerProvider: String?
        var headerVoice: String?
        trace("sdp_post_started", LiveVoiceTraceDetail())
        let response: ConnectResponse = try await client.postFast(
            "/v1/voice/connect",
            body: ConnectRequest(
                session_id: sessionID,
                sdp: sdp,
                context: context,
                client_provider: provider.rawValue
            ),
            timeout: 12,
            onRetry: { [trace] error in
                Task { @MainActor in
                    trace("sdp_socket_retry", LiveVoiceTraceDetail(detail: error.localizedDescription))
                }
            },
            onResponse: { [trace] http in
                headerProvider = http.value(forHTTPHeaderField: "X-Jaz-Voice-Provider")?.trimmed.nilIfEmpty
                headerVoice = http.value(forHTTPHeaderField: "X-Jaz-Voice-Name")?.trimmed.nilIfEmpty
                trace("sdp_response", LiveVoiceTraceDetail())
                traceVoiceServerTiming(http, trace: trace)
            }
        )
        try Task.checkCancellation()
        let returnedProvider = try LiveVoiceProvider.parse(headerProvider ?? response.provider)
        guard returnedProvider != .claude else {
            throw LiveVoiceProviderSwitchError.switchedToClaude
        }
        provider = returnedProvider
        onConnectMetadata?(LiveVoiceConnectMetadata(provider: returnedProvider, voice: headerVoice ?? response.voice?.trimmed.nilIfEmpty))
        guard !closed else { return }
        let answer = try LiveVoiceProtocol.validateAnswerSDP(response.sdp)
        try await beforeRemoteAnswer?()
        try Task.checkCancellation()
        guard !closed else { return }
        try await peer.setRemoteAnswer(answer)
        trace("sdp_answer_applied", LiveVoiceTraceDetail())
    }

    func append(text: String, speak: Bool, delegationID: String?, sourceSeq: Int?) {
        guard !ending, !closed else { return }
        guard ready, peer.isDataChannelOpen else {
            trace("context_failed", LiveVoiceTraceDetail(requestID: delegationID, sourceSeq: sourceSeq))
            fail("Voice could not receive the agent result. It remains available in the chat.")
            return
        }
        if let sourceSeq {
            trace("result_available", LiveVoiceTraceDetail(requestID: delegationID, sourceSeq: sourceSeq))
        }
        let events = LiveVoiceProtocol.contextEvents(
            provider: provider,
            text: text,
            speak: speak,
            delegationID: delegationID
        )
        guard !events.isEmpty else { return }
        var touchedKeys: Set<String> = []
        // Pipeline all 480-byte chunks back-to-back over the ordered SCTP channel
        // with a single completion timeout barrier per key instead of serial RTT stalls.
        for event in events {
            guard !closed else { return }
            let key = provider == .openai ? (delegationID ?? "") : event.eventID
            do {
                try peer.sendDataChannelMessage(event.json)
            } catch {
                fail("Voice could not receive the agent result. It remains available in the chat.")
                return
            }
            var queue = appends[key] ?? []
            queue.append(InFlightAppend(event: event, sourceSeq: sourceSeq))
            appends[key] = queue
            touchedKeys.insert(key)
            trace("context_sent", LiveVoiceTraceDetail(
                requestID: event.delegationID,
                eventID: event.eventID,
                sourceSeq: sourceSeq,
                detail: event.type
            ))
        }
        for key in touchedKeys {
            armAppendTimeout(for: key)
        }
    }

    func end() {
        guard !closed, !ending else { return }
        ending = true
        closeTimer?.cancel()
        if ready, peer.isDataChannelOpen {
            do {
                try peer.sendDataChannelMessage(#"{"type":"session.close"}"#)
                closeTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, !Task.isCancelled, !closed else { return }
                    dispose()
                    onEvent(.closed)
                }
            } catch {
                dispose()
                onEvent(.closed)
            }
        } else {
            dispose()
            onEvent(.closed)
        }
    }

    func dispose() {
        guard !closed else { return }
        closed = true
        closeTimer?.cancel()
        closeTimer = nil
        for timer in appendTimers.values {
            timer.cancel()
        }
        appendTimers.removeAll()
        appends.removeAll()
        peer.onDataChannelMessage = nil
        peer.onDataChannelClose = nil
    }

    private func armAppendTimeout(for key: String) {
        appendTimers[key]?.cancel()
        appendTimers[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, !closed, !(appends[key]?.isEmpty ?? true) else { return }
            fail("Voice did not acknowledge the agent update. It remains available in the chat.")
        }
    }

    private func handleDataChannelMessage(_ text: String) {
        guard !closed else { return }
        guard let wire = try? JSONDecoder().decode(OpenAIWireEvent.self, from: Data(text.utf8)) else {
            fail("The voice provider sent an invalid event.")
            return
        }

        if let expectedBotName, let status = wire.instructionsIdentityStatus(expectedBotName: expectedBotName) {
            trace("startup_instructions_identity", LiveVoiceTraceDetail(detail: "\(wire.type) \(status.rawValue)"))
        }

        if wire.isAppendAck {
            let key = provider == .openai ? (wire.delegationItemID ?? "") : (wire.clientEventID ?? "")
            var queue = appends[key] ?? []
            let sent: InFlightAppend?
            if let ackEventID = wire.clientEventID?.nilIfEmpty,
               let matchIndex = queue.firstIndex(where: { $0.event.eventID == ackEventID }) {
                sent = queue.remove(at: matchIndex)
            } else if !queue.isEmpty {
                sent = queue.removeFirst()
            } else {
                sent = nil
            }
            trace("append_ack", LiveVoiceTraceDetail(
                requestID: wire.delegationItemID ?? wire.delegationID,
                eventID: sent?.event.eventID,
                sourceSeq: sent?.sourceSeq,
                providerStartMS: wire.startMS,
                providerEndMS: wire.endMS,
                detail: sent != nil ? wire.type : "Unmatched \(wire.type)"
            ))
            if queue.isEmpty {
                appends.removeValue(forKey: key)
                appendTimers.removeValue(forKey: key)?.cancel()
            } else {
                appends[key] = queue
                armAppendTimeout(for: key)
            }
        }

        if (wire.type == "turn.created" || wire.type == "turn.done"), let turn = wire.turn {
            trace(wire.type, LiveVoiceTraceDetail(
                userTurnID: turn.id?.nilIfEmpty,
                providerStartMS: turn.startMS,
                providerEndMS: turn.endMS,
                detail: turn.role
            ))
        }

        guard let event = wire.toLiveVoiceEvent(), !closed else { return }
        if case .error = event {
            trace("provider_error", LiveVoiceTraceDetail())
        }
        if case .ready = event {
            ready = true
            closeTimer?.cancel()
        }
        if case .closed = event {
            dispose()
        }
        onEvent(event)
    }

    private func handleDataChannelClose() {
        guard !closed else { return }
        if ending {
            dispose()
            onEvent(.closed)
        } else {
            fail(ready
                ? "The voice provider’s WebRTC data channel closed."
                : "The WebRTC data channel closed before the voice provider was ready.")
        }
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        trace("connection_failed", LiveVoiceTraceDetail(detail: message))
        dispose()
        onEvent(.error(message))
    }
}

/// Signaling adapter for Claude Account (`claude`) relayed through the Jaz backend
/// and connected Jaz Desktop app. Skips the redundant `POST /v1/voice/connect`
/// and `/health` preflight because the backend relay calls `PrepareClaude` directly.
@MainActor
final class ClaudeVoiceSignaling: LiveVoiceSignaling {
    private struct PendingTool {
        var id: String
        var name: String
        var index: Int?
        var json: String
    }

    private struct ClaudeWireEvent: Decodable {
        struct ContentBlock: Decodable {
            var type: String?
            var text: String?
            var id: String?
            var name: String?
            var input: [String: JSONValue]?
        }

        struct EventData: Decodable {
            var displayMessage: String?
            var errorCode: String?
            var sender: String?
            var messageUUID: String?
            var content: [ContentBlock]?

            enum CodingKeys: String, CodingKey {
                case sender, content
                case displayMessage = "display_message"
                case errorCode = "error_code"
                case messageUUID = "message_uuid"
            }
        }

        struct SSEMessage: Decodable {
            var model: String?
            var uuid: String?
            var id: String?
            var parentUUID: String?

            enum CodingKeys: String, CodingKey {
                case model, uuid, id
                case parentUUID = "parent_uuid"
            }
        }

        struct SSEDelta: Decodable {
            var text: String?
            var partialJSON: String?

            enum CodingKeys: String, CodingKey {
                case text
                case partialJSON = "partial_json"
            }
        }

        struct SSEData: Decodable {
            var index: Int?
            var message: SSEMessage?
            var contentBlock: ContentBlock?
            var delta: SSEDelta?

            enum CodingKeys: String, CodingKey {
                case index, message, delta
                case contentBlock = "content_block"
            }
        }

        struct SSEEnvelope: Decodable {
            var type: String
            var data: SSEData?
        }

        var type: String
        var text: String?
        var data: EventData?
        var event: SSEEnvelope?
    }

    private let peer: any LiveVoicePeerTransport
    private let client: APIClient
    private let onEvent: (LiveVoiceEvent) -> Void
    private let trace: LiveVoiceTrace
    private let callID = UUID().uuidString.lowercased()
    private var relay: LiveVoiceClaudeRelay?
    private var closed = false
    private var assistantID: String?
    private var humanID: String?
    private var activeTool: PendingTool?
    private var tools: [String: String] = [:]
    private var pendingUpdates: Task<Void, Never>?

    init(
        peer: any LiveVoicePeerTransport,
        client: APIClient,
        onEvent: @escaping (LiveVoiceEvent) -> Void,
        trace: @escaping LiveVoiceTrace
    ) {
        self.peer = peer
        self.client = client
        self.onEvent = onEvent
        self.trace = trace
    }

    func start(
        sessionID: String,
        sdp: String,
        context: String,
        beforeRemoteAnswer: (@MainActor () async throws -> Void)? = nil
    ) async throws {
        trace("relay_started", LiveVoiceTraceDetail())
        let socket = try await client.webSocketTask("/v1/sessions/\(sessionID)/voice/claude", verifyHealth: false)
        if Task.isCancelled || closed {
            socket.cancel(with: .normalClosure, reason: nil)
            throw CancellationError()
        }
        let relay = LiveVoiceClaudeRelay(socket: socket, id: callID) { [weak self] data in
            self?.receive(rawJSON: data)
        }
        self.relay = relay
        let answerValue = try await relay.request([
            "type": "start",
            "options": ["sdp": sdp, "context": context]
        ])
        trace("sdp_response", LiveVoiceTraceDetail())
        if Task.isCancelled || closed { return }
        let answerString: String?
        if case let .string(value) = answerValue {
            answerString = value
        } else {
            answerString = nil
        }
        let answer = try LiveVoiceProtocol.validateAnswerSDP(answerString)
        try await beforeRemoteAnswer?()
        try Task.checkCancellation()
        guard !closed else { return }
        try await peer.setRemoteAnswer(answer)
        guard !closed else { return }
        trace("sdp_answer_applied", LiveVoiceTraceDetail())
        onEvent(.ready)
    }

    func append(text: String, speak: Bool, delegationID: String?, sourceSeq: Int?) {
        guard !closed else { return }
        enqueueRelay { [weak self] relay in
            guard let self else { return }
            if let delegationID, tools[delegationID] == "pending" {
                tools[delegationID] = "answered"
                _ = try await relay.request([
                    "type": "result",
                    "toolUseId": delegationID,
                    "text": text,
                    "isError": false
                ])
            } else {
                struct ObservationPayload: Encodable {
                    struct Body: Encodable {
                        let kind = "observation"
                        let text: String
                        let respond: Bool
                    }
                    let type = "user_message"
                    let data: Body
                }
                let encoded = try JSONEncoder().encode(ObservationPayload(data: .init(text: text, respond: speak)))
                _ = try await relay.request(["type": "send", "data": String(decoding: encoded, as: UTF8.self)])
            }
            trace("context_sent", LiveVoiceTraceDetail(requestID: delegationID, sourceSeq: sourceSeq, detail: "Claude agent update"))
        }
    }

    func end() {
        dispose()
        onEvent(.closed)
    }

    func dispose() {
        guard !closed else { return }
        closed = true
        pendingUpdates?.cancel()
        pendingUpdates = nil
        if let relay {
            self.relay = nil
            Task { @MainActor in
                _ = try? await relay.request(["type": "close"], timeout: .seconds(2))
                relay.close()
            }
        }
    }

    private func enqueueRelay(_ operation: @escaping @MainActor (LiveVoiceClaudeRelay) async throws -> Void) {
        let previous = pendingUpdates
        pendingUpdates = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !closed, !Task.isCancelled, let relay else { return }
            do {
                try await operation(relay)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    private func receive(rawJSON: String) {
        guard !closed else { return }
        guard let wire = try? JSONDecoder().decode(ClaudeWireEvent.self, from: Data(rawJSON.utf8)) else {
            fail("Claude sent an invalid voice event.")
            return
        }

        switch wire.type {
        case "jaz_disconnected":
            fail("Claude voice disconnected. Start voice again to reconnect.")
        case "error":
            let message = wire.data?.displayMessage
                ?? ("Claude voice reported an error: " + (wire.data?.errorCode ?? "unknown"))
            fail(message)
        case "transcript_interim":
            if let text = wire.text, !text.isEmpty {
                onEvent(.transcript(role: "user", text: text, at: nil, turnBased: false, replace: true, userTurnID: nil))
            }
        case "message_complete":
            guard let message = wire.data, let sender = message.sender, sender == "human" || sender == "assistant" else { return }
            let text = (message.content ?? [])
                .filter { $0.type == "text" }
                .map { $0.text ?? "" }
                .joined()
            let role = sender == "human" ? "user" : "assistant"
            let userTurnID = role == "user" ? message.messageUUID?.nilIfEmpty : assistantID
            onEvent(.transcriptDone(role: role, text: text, userTurnID: userTurnID))
        case "message_sse":
            guard let sse = wire.event else { return }
            handleSSE(sse)
        default:
            break
        }
    }

    private func handleSSE(_ sse: ClaudeWireEvent.SSEEnvelope) {
        let sseData = sse.data
        switch sse.type {
        case "message_start":
            let message = sseData?.message
            trace("voice_model", LiveVoiceTraceDetail(detail: message?.model ?? "unknown"))
            assistantID = message?.uuid?.nilIfEmpty ?? message?.id?.nilIfEmpty
            humanID = message?.parentUUID?.nilIfEmpty
            onEvent(.turnStarted(role: "assistant", userTurnID: assistantID ?? UUID().uuidString.lowercased()))
        case "content_block_start":
            if let block = sseData?.contentBlock,
               block.type == "tool_use",
               let id = block.id?.nilIfEmpty,
               let name = block.name?.nilIfEmpty {
                let initialJSON: String
                if let input = block.input, !input.isEmpty, let encoded = JSONValue.object(input).text {
                    initialJSON = encoded
                } else {
                    initialJSON = ""
                }
                activeTool = PendingTool(id: id, name: name, index: sseData?.index, json: initialJSON)
            }
        case "content_block_delta":
            if let text = sseData?.delta?.text, !text.isEmpty {
                onEvent(.transcript(role: "assistant", text: text, at: nil, turnBased: true, replace: false, userTurnID: assistantID))
            }
            if var tool = activeTool, sseData?.index == tool.index, let partial = sseData?.delta?.partialJSON {
                tool.json += partial
                activeTool = tool
            }
        case "content_block_stop":
            guard let tool = activeTool, sseData?.index == tool.index else { return }
            activeTool = nil
            struct ToolRequestInput: Decodable {
                var request: String?
            }
            let input = try? JSONDecoder().decode(ToolRequestInput.self, from: Data((tool.json.isEmpty ? "{}" : tool.json).utf8))
            let requestText = input?.request?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if tool.name != "jaz_agent" || requestText.isEmpty {
                enqueueRelay { relay in
                    _ = try await relay.request([
                        "type": "result",
                        "toolUseId": tool.id,
                        "text": "This tool requires a nonempty request for the selected Jaz agent.",
                        "isError": true
                    ])
                }
                return
            }
            if tools[tool.id] == nil {
                tools[tool.id] = "pending"
                onEvent(.delegation(id: tool.id, text: input?.request, at: nil, turnBased: true, userTurnID: humanID))
            }
        default:
            break
        }
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        dispose()
        onEvent(.error(message))
    }
}
