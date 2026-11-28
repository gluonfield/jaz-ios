import Foundation

@MainActor
protocol LiveVoicePeerTransport: AnyObject {
    var onDataChannelMessage: ((String) -> Void)? { get set }
    var onDataChannelClose: (() -> Void)? { get set }
    var onConnectionFailed: (() -> Void)? { get set }
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)? { get set }

    var isDataChannelOpen: Bool { get }

    /// Synchronously claims the device audio session before any network await so
    /// background intents keep microphone entitlement.
    func prepareAudioSession() throws

    /// Prepares audio capture, optional data channel, and SDP offer with fast ICE.
    func createOffer(withDataChannel: Bool) async throws -> String

    func setRemoteAnswer(_ sdp: String) async throws
    func sendDataChannelMessage(_ text: String) throws
    func setMicrophoneMuted(_ muted: Bool)
    func setSpeakerMuted(_ muted: Bool)
    func close()
}

@MainActor
protocol LiveVoiceSignaling: AnyObject {
    func start(sessionID: String, sdp: String, context: String) async throws
    func append(text: String, speak: Bool, delegationID: String?, sourceSeq: Int?)
    func end()
    func dispose()
}

typealias LiveVoiceTrace = @MainActor (_ stage: String, _ detail: LiveVoiceTraceDetail) -> Void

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

/// Signaling adapter for OpenAI Account (`openai`) and OpenAI API (`openai-api-key`).
@MainActor
final class OpenAIVoiceSignaling: LiveVoiceSignaling {
    private final class QueuedAppend {
        let eventID: String
        let type: String
        let delegationID: String?
        let payload: [String: Any]
        let sourceSeq: Int?
        var timer: Task<Void, Never>?

        init(eventID: String, type: String, delegationID: String?, payload: [String: Any], sourceSeq: Int?) {
            self.eventID = eventID
            self.type = type
            self.delegationID = delegationID
            self.payload = payload
            self.sourceSeq = sourceSeq
        }
    }

    private let peer: any LiveVoicePeerTransport
    private let client: APIClient
    private let provider: LiveVoiceProvider
    private let onEvent: (LiveVoiceEvent) -> Void
    private let trace: LiveVoiceTrace
    private var appends: [String: [QueuedAppend]] = [:]
    private var ready = false
    private var ending = false
    private var closed = false
    private var closeTimer: Task<Void, Never>?

    init(
        peer: any LiveVoicePeerTransport,
        client: APIClient,
        provider: LiveVoiceProvider,
        onEvent: @escaping (LiveVoiceEvent) -> Void,
        trace: @escaping LiveVoiceTrace
    ) {
        self.peer = peer
        self.client = client
        self.provider = provider
        self.onEvent = onEvent
        self.trace = trace

        peer.onDataChannelMessage = { [weak self] text in
            self?.handleDataChannelMessage(text)
        }
        peer.onDataChannelClose = { [weak self] in
            self?.handleDataChannelClose()
        }
    }

    func start(sessionID: String, sdp: String, context: String) async throws {
        struct ConnectRequest: Encodable {
            let session_id: String
            let sdp: String
            let context: String
        }
        struct ConnectResponse: Decodable {
            let provider: String?
            let sdp: String?
        }

        let response: ConnectResponse = try await client.post(
            "/v1/voice/connect",
            body: ConnectRequest(session_id: sessionID, sdp: sdp, context: context)
        )
        try Task.checkCancellation()
        let returnedProvider = try LiveVoiceProvider.parse(response.provider)
        guard returnedProvider == provider, returnedProvider != .claude else {
            throw LiveVoiceError("Voice provider changed. Start voice again.")
        }
        guard !closed else { return }
        let answer = try LiveVoiceProtocol.validateAnswerSDP(response.sdp)
        try await peer.setRemoteAnswer(answer)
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
        for event in LiveVoiceProtocol.contextEvents(provider: provider, text: text, speak: speak, delegationID: delegationID) {
            guard !closed else { return }
            let key = provider == .openai ? (delegationID ?? "") : event.eventID
            let item = QueuedAppend(
                eventID: event.eventID,
                type: event.type,
                delegationID: event.delegationID,
                payload: event.payload,
                sourceSeq: sourceSeq
            )
            var queue = appends[key] ?? []
            queue.append(item)
            appends[key] = queue
            if queue.count == 1 {
                sendNextContext(for: key)
            }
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
        for queue in appends.values {
            for item in queue {
                item.timer?.cancel()
            }
        }
        appends.removeAll()
        peer.onDataChannelMessage = nil
        peer.onDataChannelClose = nil
    }

    private func sendNextContext(for key: String) {
        guard let next = appends[key]?.first else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: next.payload)
            guard let text = String(data: data, encoding: .utf8) else {
                throw LiveVoiceError("Could not encode voice context.")
            }
            try peer.sendDataChannelMessage(text)
            trace("context_sent", LiveVoiceTraceDetail(
                requestID: next.delegationID,
                eventID: next.eventID,
                sourceSeq: next.sourceSeq,
                detail: next.type
            ))
            next.timer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled, !closed else { return }
                fail("Voice did not acknowledge the agent update. It remains available in the chat.")
            }
        } catch {
            fail("Voice could not receive the agent result. It remains available in the chat.")
        }
    }

    private func handleDataChannelMessage(_ text: String) {
        guard !closed else { return }
        guard let data = text.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = raw["type"] as? String
        else {
            fail("The voice provider sent an invalid event.")
            return
        }

        if ["delegation.context.appended", "session.context.appended", "session.thinking.appended", "session.commentary.appended"].contains(type) {
            let key: String
            if provider == .openai {
                key = (raw["delegation_item_id"] as? String) ?? ""
            } else {
                key = (raw["client_event_id"] as? String) ?? ""
            }
            var queue = appends[key] ?? []
            let sent = queue.isEmpty ? nil : queue.removeFirst()
            sent?.timer?.cancel()
            trace("append_ack", LiveVoiceTraceDetail(
                requestID: (raw["delegation_item_id"] as? String) ?? (raw["delegation_id"] as? String),
                eventID: sent?.eventID,
                sourceSeq: sent?.sourceSeq,
                providerStartMS: LiveVoiceProtocol.doubleValue(raw["start_ms"]),
                providerEndMS: LiveVoiceProtocol.doubleValue(raw["end_ms"]),
                detail: sent != nil ? type : "Unmatched \(type)"
            ))
            if queue.isEmpty {
                appends.removeValue(forKey: key)
            } else {
                appends[key] = queue
                sendNextContext(for: key)
            }
        }

        if type == "turn.created" || type == "turn.done", let turn = raw["turn"] as? [String: Any] {
            trace(type, LiveVoiceTraceDetail(
                userTurnID: LiveVoiceProtocol.nonEmptyString(turn["id"]),
                providerStartMS: LiveVoiceProtocol.doubleValue(turn["start_ms"]),
                providerEndMS: LiveVoiceProtocol.doubleValue(turn["end_ms"]),
                detail: turn["role"] as? String
            ))
        }

        guard let event = LiveVoiceProtocol.decodeOpenAIEvent(from: raw), !closed else { return }
        if case let .error(message) = event {
            trace("provider_error", LiveVoiceTraceDetail(detail: String(message.prefix(512))))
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
            fail("Voice disconnected. Start voice again to reconnect.")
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

    func start(sessionID: String, sdp: String, context: String) async throws {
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
        if Task.isCancelled || closed { return }
        let answer = try LiveVoiceProtocol.validateAnswerSDP(answerValue.stringValue)
        try await peer.setRemoteAnswer(answer)
        guard !closed else { return }
        onEvent(.ready)
    }

    func append(text: String, speak: Bool, delegationID: String?, sourceSeq: Int?) {
        guard !closed else { return }
        let previous = pendingUpdates
        pendingUpdates = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !closed, !Task.isCancelled, let relay else { return }
            do {
                if let delegationID, tools[delegationID] == "pending" {
                    tools[delegationID] = "answered"
                    _ = try await relay.request([
                        "type": "result",
                        "toolUseId": delegationID,
                        "text": text,
                        "isError": false
                    ])
                } else {
                    let observation: [String: Any] = [
                        "type": "user_message",
                        "data": ["kind": "observation", "text": text, "respond": speak]
                    ]
                    let encoded = try JSONSerialization.data(withJSONObject: observation)
                    guard let jsonString = String(data: encoded, encoding: .utf8) else { return }
                    _ = try await relay.request(["type": "send", "data": jsonString])
                }
                trace("context_sent", LiveVoiceTraceDetail(requestID: delegationID, sourceSeq: sourceSeq, detail: "Claude agent update"))
            } catch {
                fail(error.localizedDescription)
            }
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
                _ = try? await relay.request(["type": "close"])
                relay.close()
            }
        }
    }

    private func receive(rawJSON: String) {
        guard !closed else { return }
        guard let data = rawJSON.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String
        else {
            fail("Claude sent an invalid voice event.")
            return
        }

        if type == "jaz_disconnected" {
            fail("Claude voice disconnected. Start voice again to reconnect.")
            return
        }
        if type == "error" {
            let info = event["data"] as? [String: Any]
            let message = (info?["display_message"] as? String)
                ?? ("Claude voice reported an error: " + ((info?["error_code"] as? String) ?? "unknown"))
            fail(message)
            return
        }
        if type == "transcript_interim", let text = event["text"] as? String, !text.isEmpty {
            onEvent(.transcript(role: "user", text: text, at: nil, turnBased: false, replace: true, userTurnID: nil))
            return
        }
        if type == "message_complete" {
            guard let message = event["data"] as? [String: Any],
                  let sender = message["sender"] as? String,
                  sender == "human" || sender == "assistant"
            else { return }
            let blocks = (message["content"] as? [[String: Any]]) ?? []
            let text = blocks
                .filter { $0["type"] as? String == "text" }
                .map { $0["text"] as? String ?? "" }
                .joined()
            let role = sender == "human" ? "user" : "assistant"
            let userTurnID = role == "user" ? LiveVoiceProtocol.nonEmptyString(message["message_uuid"]) : assistantID
            onEvent(.transcriptDone(role: role, text: text, userTurnID: userTurnID))
            return
        }
        guard type == "message_sse",
              let sse = event["event"] as? [String: Any],
              let sseType = sse["type"] as? String
        else { return }
        let sseData = sse["data"] as? [String: Any]

        switch sseType {
        case "message_start":
            let message = sseData?["message"] as? [String: Any]
            trace("voice_model", LiveVoiceTraceDetail(detail: (message?["model"] as? String) ?? "unknown"))
            assistantID = LiveVoiceProtocol.nonEmptyString(message?["uuid"]) ?? LiveVoiceProtocol.nonEmptyString(message?["id"])
            humanID = LiveVoiceProtocol.nonEmptyString(message?["parent_uuid"])
            onEvent(.turnStarted(role: "assistant", userTurnID: assistantID ?? UUID().uuidString.lowercased()))
        case "content_block_start":
            if let block = sseData?["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use",
               let id = LiveVoiceProtocol.nonEmptyString(block["id"]),
               let name = LiveVoiceProtocol.nonEmptyString(block["name"]) {
                let initialJSON: String
                if let input = block["input"] as? [String: Any], !input.isEmpty,
                   let serialized = try? JSONSerialization.data(withJSONObject: input),
                   let string = String(data: serialized, encoding: .utf8) {
                    initialJSON = string
                } else {
                    initialJSON = ""
                }
                activeTool = PendingTool(id: id, name: name, index: sseData?["index"] as? Int, json: initialJSON)
            }
        case "content_block_delta":
            let delta = sseData?["delta"] as? [String: Any]
            if let text = delta?["text"] as? String, !text.isEmpty {
                onEvent(.transcript(role: "assistant", text: text, at: nil, turnBased: true, replace: false, userTurnID: assistantID))
            }
            if var tool = activeTool, (sseData?["index"] as? Int) == tool.index, let partial = delta?["partial_json"] as? String {
                tool.json += partial
                activeTool = tool
            }
        case "content_block_stop":
            guard let tool = activeTool, (sseData?["index"] as? Int) == tool.index else { return }
            activeTool = nil
            let parsed = (try? JSONSerialization.jsonObject(with: Data((tool.json.isEmpty ? "{}" : tool.json).utf8)) as? [String: Any]) ?? [:]
            let requestText = (parsed["request"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if tool.name != "jaz_agent" || requestText.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self, let relay else { return }
                    do {
                        _ = try await relay.request([
                            "type": "result",
                            "toolUseId": tool.id,
                            "text": "This tool requires a nonempty request for the selected Jaz agent.",
                            "isError": true
                        ])
                    } catch {
                        fail(error.localizedDescription)
                    }
                }
                return
            }
            if tools[tool.id] == nil {
                tools[tool.id] = "pending"
                onEvent(.delegation(id: tool.id, text: parsed["request"] as? String, at: nil, turnBased: true, userTurnID: humanID))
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
