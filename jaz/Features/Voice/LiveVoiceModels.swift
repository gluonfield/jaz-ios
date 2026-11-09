import Foundation

nonisolated struct LiveVoiceSettings: Codable, Sendable {
    var agent: String
    var provider: String
    var voice: String
    var voices: [String]
    var providers: [Provider]

    var unavailableOnIOSReason: String? {
        if !Self.supportsIOS(provider) {
            return "This voice connection is unavailable in the iOS app. Choose another connection in Voice settings."
        }
        let selected = providers.first { $0.id == provider }
        return selected?.available == true ? nil : selected?.reason ?? "This voice connection is unavailable. Check Voice settings."
    }

    static func supportsIOS(_ provider: String) -> Bool {
        provider == "openai" || provider == "openai-api-key" || provider == "claude"
    }

    struct Provider: Codable, Identifiable, Sendable {
        var id: String
        var label: String
        var available: Bool
        var reason: String?

        var availableOnIOS: Bool {
            available && LiveVoiceSettings.supportsIOS(id)
        }
    }
}

nonisolated struct LiveVoiceRelayStatus: Decodable, Sendable {
    var available: Bool
    var reason: String?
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

/// Keeps provider and server event fields intact across the native bridge.
/// Authentication and endpoint selection stay in Swift.
nonisolated enum LiveVoiceJSON: Codable, Equatable, Sendable {
    case object([String: LiveVoiceJSON])
    case array([LiveVoiceJSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let decoded = try? value.decode(Bool.self) {
            self = .bool(decoded)
        } else if let decoded = try? value.decode(Double.self) {
            self = .number(decoded)
        } else if let decoded = try? value.decode(String.self) {
            self = .string(decoded)
        } else if let decoded = try? value.decode([String: LiveVoiceJSON].self) {
            self = .object(decoded)
        } else {
            self = .array(try value.decode([LiveVoiceJSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let object):
            try value.encode(object)
        case .array(let array):
            try value.encode(array)
        case .string(let string):
            try value.encode(string)
        case .number(let number):
            try value.encode(number)
        case .bool(let bool):
            try value.encode(bool)
        case .null:
            try value.encodeNil()
        }
    }

    static func decode(_ value: Any) throws -> LiveVoiceJSON {
        try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed))
    }

    var foundationValue: Any {
        switch self {
        case .object(let object):
            object.mapValues(\.foundationValue)
        case .array(let array):
            array.map(\.foundationValue)
        case .string(let string):
            string
        case .number(let number):
            number
        case .bool(let bool):
            bool
        case .null:
            NSNull()
        }
    }

    subscript(key: String) -> LiveVoiceJSON? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var integer: Int? {
        guard case .number(let number) = self else { return nil }
        return Int(exactly: number)
    }
}
