import Foundation

nonisolated struct CloudModelEntry: Decodable, Equatable, Sendable {
    var value: String
    var label: String
    var aliases: [String]?
    var contextLength: Int?
    var openRouterID: String?
    var reasoning: ModelReasoningCapabilities?

    enum CodingKeys: String, CodingKey {
        case value
        case label
        case aliases
        case contextLength = "context_length"
        case openRouterID = "openrouter_id"
        case reasoning
    }

    init(
        value: String,
        label: String? = nil,
        aliases: [String]? = nil,
        contextLength: Int? = nil,
        openRouterID: String? = nil,
        reasoning: ModelReasoningCapabilities? = nil
    ) {
        self.value = value
        self.label = label ?? Self.defaultLabel(for: value)
        self.aliases = aliases
        self.contextLength = contextLength
        self.openRouterID = openRouterID
        self.reasoning = reasoning
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            value = trimmed
            label = Self.defaultLabel(for: trimmed)
            aliases = nil
            contextLength = nil
            openRouterID = nil
            reasoning = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = try container.decode(String.self, forKey: .value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        value = rawValue
        let rawLabel = try container.decodeIfPresent(String.self, forKey: .label)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        label = (rawLabel?.isEmpty == false ? rawLabel : nil) ?? Self.defaultLabel(for: rawValue)
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
        contextLength = try container.decodeIfPresent(Int.self, forKey: .contextLength)
        openRouterID = try container.decodeIfPresent(String.self, forKey: .openRouterID)
        reasoning = try container.decodeIfPresent(ModelReasoningCapabilities.self, forKey: .reasoning)
    }

    static func defaultLabel(for value: String) -> String {
        if let slash = value.lastIndex(of: "/"), slash < value.index(before: value.endIndex) {
            return String(value[value.index(after: slash)...])
        }
        return value
    }
}

nonisolated struct CloudModelProfile: Decodable, Equatable, Sendable {
    var profileID: String
    var provider: String
    var displayName: String
    var agent: String?
    var baseURL: String?
    var defaultModel: String?
    var models: [CloudModelEntry]?
    var defaultEffort: String?

    enum CodingKeys: String, CodingKey {
        case profileID = "profile_id"
        case provider
        case displayName = "display_name"
        case agent
        case baseURL = "base_url"
        case defaultModel = "default_model"
        case models
        case defaultEffort = "default_effort"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try container.decode(String.self, forKey: .profileID)
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL)
        defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel)
        models = try container.decodeIfPresent([CloudModelEntry].self, forKey: .models)
        defaultEffort = try container.decodeIfPresent(String.self, forKey: .defaultEffort)
    }
}

nonisolated struct CloudModelsResponse: Decodable, Sendable {
    var models: [CloudModelProfile]?

    enum CodingKeys: String, CodingKey {
        case models
        case profiles
        case modelProfiles = "model_profiles"
    }

    init(models: [CloudModelProfile]?) {
        self.models = models
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let bare = try? single.decode([CloudModelProfile].self) {
            models = bare
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decoded = try container.decodeIfPresent([CloudModelProfile].self, forKey: .models) {
            models = decoded
        } else if let decoded = try container.decodeIfPresent([CloudModelProfile].self, forKey: .profiles) {
            models = decoded
        } else {
            models = try container.decodeIfPresent([CloudModelProfile].self, forKey: .modelProfiles)
        }
    }
}

typealias CloudSpace = JazProject

nonisolated struct CloudSpacesResponse: Decodable, Sendable {
    var spaces: [JazProject]?
}

nonisolated struct CloudPresignUploadRequest: Encodable, Sendable {
    var relpath: String
    var contentType: String
    var sha256: String
    var sizeBytes: Int

    enum CodingKeys: String, CodingKey {
        case relpath
        case contentType = "content_type"
        case sha256
        case sizeBytes = "size_bytes"
    }
}

nonisolated struct CloudPresignUploadResponse: Decodable, Equatable, Sendable {
    var inputID: String
    var relpath: String
    var objectKey: String
    var contentType: String?
    var putURL: String
    var headers: [String: String]?

    enum CodingKeys: String, CodingKey {
        case inputID = "input_id"
        case relpath
        case objectKey = "object_key"
        case contentType = "content_type"
        case putURL = "put_url"
        case headers
    }
}

nonisolated struct CloudCommitUploadRequest: Encodable, Sendable {
    var inputID: String
    var relpath: String
    var objectKey: String
    var sha256: String
    var sizeBytes: Int
    var contentType: String

    enum CodingKeys: String, CodingKey {
        case inputID = "input_id"
        case relpath
        case objectKey = "object_key"
        case sha256
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
    }
}

nonisolated struct CloudCommitUploadResponse: Decodable, Sendable {
    var inputID: String
    var relpath: String
    var sizeBytes: Int
    var contentType: String

    enum CodingKeys: String, CodingKey {
        case inputID = "input_id"
        case relpath
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
    }
}

nonisolated struct CloudLoopWebhookSecret: Decodable, Equatable, Sendable {
    var secret: String
    var webhookURL: String

    enum CodingKeys: String, CodingKey {
        case secret
        case webhookURL = "webhook_url"
    }
}
