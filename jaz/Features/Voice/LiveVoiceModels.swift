import Foundation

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

    init(
        agent: String,
        provider: String,
        voice: String,
        voices: [String],
        providers: [Provider],
        serverBotContext: Bool? = nil
    ) {
        self.agent = agent
        self.provider = provider
        self.voice = voice
        self.voices = voices
        self.providers = providers
        self.serverBotContext = serverBotContext
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agent = try container.decodeIfPresent(String.self, forKey: .agent) ?? ""
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        voice = try container.decodeIfPresent(String.self, forKey: .voice) ?? ""
        voices = try container.decodeIfPresent([String].self, forKey: .voices) ?? []
        providers = try container.decodeIfPresent([Provider].self, forKey: .providers) ?? []
        serverBotContext = try container.decodeIfPresent(Bool.self, forKey: .serverBotContext)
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
    private let payload: SessionMessagesPayload?

    var history: ThreadDetail? {
        history(isCloud: false)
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
