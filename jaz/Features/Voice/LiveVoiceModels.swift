import Foundation

/// Transport routing for live voice on Local (`/v1/sessions/*`) vs Jaz Cloud
/// (`/v1/threads/*` with `?format=session` and `Last-Event-ID` SSE resume).
nonisolated struct LiveVoiceEndpoints: Equatable, Sendable {
    var mode: ServerMode
    var sseResume: Bool

    static let local = LiveVoiceEndpoints(mode: .local, sseResume: false)

    static func cloud(sseResume: Bool = true) -> LiveVoiceEndpoints {
        LiveVoiceEndpoints(mode: .cloud, sseResume: sseResume)
    }

    var isCloud: Bool { mode == .cloud }
    var supportsClaudeRelay: Bool { !isCloud }

    private var conversationRoot: String { isCloud ? "threads" : "sessions" }

    func snapshotPath(sessionID: String) -> String {
        let base = Self.path(["v1", conversationRoot, sessionID, "messages"])
        let query = isCloud
            ? [URLQueryItem(name: "limit", value: "200")]
            : [URLQueryItem(name: "turns", value: "14")]
        return Self.query(base, items: query)
    }

    func eventsPath(sessionID: String, afterSeq: Int) -> String {
        let base = Self.path(["v1", conversationRoot, sessionID, "events"])
        var query: [URLQueryItem] = []
        if isCloud {
            query.append(URLQueryItem(name: "format", value: "session"))
        }
        query.append(URLQueryItem(name: "after_seq", value: String(afterSeq)))
        return Self.query(base, items: query)
    }

    func transcriptPath(sessionID: String) -> String {
        Self.path(["v1", conversationRoot, sessionID, "voice", "transcript"])
    }

    func diagnosticsPath(sessionID: String) -> String {
        Self.path(["v1", conversationRoot, sessionID, "voice", "diagnostics"])
    }

    func agentInputPath(sessionID: String) -> String {
        Self.path(["v1", conversationRoot, sessionID, "agent", "input"])
    }

    private static func path(_ components: [String]) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        return "/" + components
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
            .joined(separator: "/")
    }

    private static func query(_ path: String, items: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.path = path
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? path
    }
}

struct LiveVoiceBackend {
    let client: APIClient
    let endpoints: LiveVoiceEndpoints
}

nonisolated struct LiveVoiceSettings: Codable, Equatable, Sendable {
    var agent: String
    var provider: String
    var voice: String
    var voices: [String]
    var providers: [Provider]
    var serverBotContext: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case agent, provider, voice, voices, providers
        case serverBotContext = "server_bot_context"
    }

    var unavailableReason: String? {
        let selected = providers.first { $0.id == provider }
        return selected?.available == true ? nil : selected?.reason ?? "This voice connection is unavailable. Check Voice settings."
    }

    struct Provider: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var label: String
        var available: Bool
        var reason: String?
    }
}

nonisolated struct LiveVoiceRelayStatus: Decodable, Sendable {
    var available: Bool
    var reason: String?
}

nonisolated struct LiveVoiceSnapshot: Decodable, Sendable {
    let context: LiveVoiceContext.Snapshot
    let payload: SessionMessagesPayload?

    var history: ThreadDetail? {
        payload.map(ThreadDetail.init(payload:))
    }

    func history(isCloud: Bool) -> ThreadDetail? {
        guard let payload else { return nil }
        let normalized = isCloud ? CloudEventMapper.normalizeMessagesPayload(payload) : payload
        return ThreadDetail(payload: normalized)
    }

    init(from decoder: Decoder) throws {
        context = try LiveVoiceContext.Snapshot(from: decoder)
        payload = try? SessionMessagesPayload(from: decoder)
    }
}
