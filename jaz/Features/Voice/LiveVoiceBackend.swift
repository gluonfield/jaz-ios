import Foundation

/// Transport routing for live voice on Local (`/v1/sessions/*`) vs Jaz Cloud
/// (`/v1/threads/*` with `?format=session` and `Last-Event-ID` SSE resume).
nonisolated struct LiveVoiceEndpoints: Equatable, Sendable {
    var mode: ServerMode
    var sseResume: Bool
    var serverBotContext: Bool = false

    static let local = LiveVoiceEndpoints(mode: .local, sseResume: false, serverBotContext: false)

    static func cloud(sseResume: Bool = true, serverBotContext: Bool = true) -> LiveVoiceEndpoints {
        LiveVoiceEndpoints(mode: .cloud, sseResume: sseResume, serverBotContext: serverBotContext)
    }

    var isCloud: Bool { mode == .cloud }
    var supportsClaudeRelay: Bool { !isCloud }

    private var conversationRoot: String { isCloud ? "threads" : "sessions" }

    func snapshotPath(sessionID: String) -> String {
        let base = RemoteSessionRepository.pathComponentPath(["v1", conversationRoot, sessionID, "messages"])
        let query = isCloud
            ? [URLQueryItem(name: "limit", value: "200")]
            : [URLQueryItem(name: "turns", value: "14")]
        return RemoteSessionRepository.queryPath(base, queryItems: query)
    }

    func eventsPath(sessionID: String, afterSeq: Int) -> String {
        let base = RemoteSessionRepository.pathComponentPath(["v1", conversationRoot, sessionID, "events"])
        var query: [URLQueryItem] = []
        if isCloud {
            query.append(URLQueryItem(name: "format", value: "session"))
        }
        query.append(URLQueryItem(name: "after_seq", value: String(afterSeq)))
        return RemoteSessionRepository.queryPath(base, queryItems: query)
    }

    func transcriptPath(sessionID: String) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", conversationRoot, sessionID, "voice", "transcript"])
    }

    func diagnosticsPath(sessionID: String) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", conversationRoot, sessionID, "voice", "diagnostics"])
    }

    func agentInputPath(sessionID: String) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", conversationRoot, sessionID, "agent", "input"])
    }
}

/// Canonical HTTP/SSE transport boundary for live voice across Local and Jaz Cloud.
@MainActor
struct LiveVoiceBackend {
    let client: APIClient
    let endpoints: LiveVoiceEndpoints

    func fetchSettings(trace: LiveVoiceTrace? = nil) async throws -> LiveVoiceSettings {
        trace?("settings_started", LiveVoiceTraceDetail())
        let value: LiveVoiceSettings = try await client.getFast(
            "/v1/settings/voice",
            timeout: 6,
            onRetry: { error in
                trace?("settings_socket_retry", LiveVoiceTraceDetail(detail: error.localizedDescription))
            },
            onResponse: { response in
                if let trace {
                    trace("settings_response", LiveVoiceTraceDetail())
                    traceVoiceServerTiming(response, trace: trace)
                }
            }
        )
        return await resolveAvailability(value)
    }

    func updateSettings(provider: String, voice: String) async throws -> LiveVoiceSettings {
        struct Update: Encodable {
            var agent: String
            var provider: String
            var voice: String
        }
        let value: LiveVoiceSettings = try await client.put(
            "/v1/settings/voice",
            body: Update(agent: provider == "claude" ? "claude" : "openai", provider: provider, voice: voice)
        )
        return await resolveAvailability(value)
    }

    func fetchSnapshot(
        sessionID: String,
        initial: Bool
    ) async throws -> (context: LiveVoiceContext.Snapshot, history: ThreadDetail?) {
        let path = endpoints.snapshotPath(sessionID: sessionID)
        if initial {
            let snapshot: LiveVoiceSnapshot = try await client.get(path)
            return (snapshot.context, snapshot.history(isCloud: endpoints.isCloud))
        }
        let context: LiveVoiceContext.Snapshot = try await client.get(path)
        return (context, nil)
    }

    func streamEvents(
        sessionID: String,
        afterSeq: Int
    ) -> AsyncThrowingStream<LiveVoiceContext.EventInfo, Error> {
        let path = endpoints.eventsPath(sessionID: sessionID, afterSeq: afterSeq)
        let replay = endpoints.sseResume
            ? SSEReplay<LiveVoiceContext.EventInfo>(afterSeq: afterSeq, sequence: { $0.seq })
            : nil
        return client.streamGet(path, as: LiveVoiceContext.EventInfo.self, replay: replay)
    }

    func normalizeEvent(_ event: LiveVoiceContext.EventInfo, sessionID: String) -> LiveVoiceContext.EventInfo {
        endpoints.isCloud ? LiveVoiceContext.normalizeStreamedCloudEvent(event, sessionID: sessionID) : event
    }

    func postAgentInput(sessionID: String, task: LiveVoiceTask, text: String, context: String) async throws {
        struct VoiceContextBlock: Encodable {
            let type: String
            let id: String
            let request_id: String
            let text: String
        }
        struct AgentInputRequest: Encodable {
            let message: String
            let contexts: [VoiceContextBlock]
            let client_request_id: String?
        }
        let body = AgentInputRequest(
            message: text,
            contexts: [VoiceContextBlock(type: "voice", id: task.callID, request_id: task.id, text: context)],
            client_request_id: endpoints.isCloud ? task.id : nil
        )
        let path = endpoints.agentInputPath(sessionID: sessionID)
        var attempt = 0
        while true {
            do {
                _ = try await client.postData(path, body: body)
                return
            } catch {
                let isClientError: Bool
                if case let APIError.http(status, _) = error, status < 500 {
                    isClientError = true
                } else {
                    isClientError = false
                }
                if attempt > 0 || Task.isCancelled || isClientError {
                    throw error
                }
                attempt += 1
            }
        }
    }

    private func resolveAvailability(_ settings: LiveVoiceSettings) async -> LiveVoiceSettings {
        var value = settings
        if endpoints.supportsClaudeRelay,
           value.provider == "claude",
           let index = value.providers.firstIndex(where: { $0.id == "claude" }) {
            do {
                let status: LiveVoiceRelayStatus = try await client.getFast("/v1/voice/claude/status", timeout: 6)
                value.providers[index].available = status.available
                value.providers[index].reason = status.reason
            } catch {
                value.providers[index].available = false
                value.providers[index].reason = error.localizedDescription
            }
        }
        return value
    }
}
