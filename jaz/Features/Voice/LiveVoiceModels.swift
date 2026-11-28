import Foundation

nonisolated struct LiveVoiceSettings: Codable, Sendable {
    var agent: String
    var provider: String
    var voice: String
    var voices: [String]
    var providers: [Provider]

    var unavailableReason: String? {
        let selected = providers.first { $0.id == provider }
        return selected?.available == true ? nil : selected?.reason ?? "This voice connection is unavailable. Check Voice settings."
    }

    struct Provider: Codable, Identifiable, Sendable {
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
    struct History: Decodable, Sendable {
        let messages: [ChatMessage]?
        @ReadableElements var events: [SessionEvent]?
    }

    let context: LiveVoiceContext.Snapshot
    let history: History?

    init(from decoder: Decoder) throws {
        context = try LiveVoiceContext.Snapshot(from: decoder)
        history = try? History(from: decoder)
    }
}

nonisolated struct LiveVoiceMessage: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var callID: String
    var role: String
    var text: String
    var at: String

    enum CodingKeys: String, CodingKey {
        case id, role, text, at
        case callID = "call_id"
    }
}
