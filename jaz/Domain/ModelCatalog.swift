import Foundation

enum ModelReasoningStatus: String, Codable, Hashable, Sendable {
    case pending
    case ready
    case unavailable
}

enum ModelReasoningScope: String, Codable, Hashable, Sendable {
    case provider
    case agent
}

struct ModelReasoningCapabilities: Codable, Hashable, Sendable {
    var status: ModelReasoningStatus
    var scope: ModelReasoningScope?
    var efforts: [String]?
    var defaultEffort: String?
    var mandatory: Bool?
    var automatic: Bool?

    enum CodingKeys: String, CodingKey {
        case status
        case scope
        case efforts
        case defaultEffort = "default_effort"
        case mandatory
        case automatic
    }

    nonisolated init(
        status: ModelReasoningStatus = .ready,
        scope: ModelReasoningScope? = nil,
        efforts: [String]? = nil,
        defaultEffort: String? = nil,
        mandatory: Bool? = nil,
        automatic: Bool? = nil
    ) {
        self.status = status
        self.scope = scope
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.mandatory = mandatory
        self.automatic = automatic
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(ModelReasoningStatus.self, forKey: .status) ?? .ready
        scope = try container.decodeIfPresent(ModelReasoningScope.self, forKey: .scope)
        efforts = try container.decodeIfPresent([String].self, forKey: .efforts)
        defaultEffort = try container.decodeIfPresent(String.self, forKey: .defaultEffort)
        mandatory = try container.decodeIfPresent(Bool.self, forKey: .mandatory)
        automatic = try container.decodeIfPresent(Bool.self, forKey: .automatic)
    }
}

struct ModelCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    var value: String
    var label: String
    var aliases: [String]?
    var contextLength: Int?
    var openRouterID: String?
    var reasoning: ModelReasoningCapabilities

    var id: String { value }

    enum CodingKeys: String, CodingKey {
        case value
        case label
        case aliases
        case contextLength = "context_length"
        case openRouterID = "openrouter_id"
        case reasoning
    }

    nonisolated init(
        value: String,
        label: String,
        aliases: [String]? = nil,
        contextLength: Int? = nil,
        openRouterID: String? = nil,
        reasoning: ModelReasoningCapabilities = ModelReasoningCapabilities()
    ) {
        self.value = value
        self.label = label
        self.aliases = aliases
        self.contextLength = contextLength
        self.openRouterID = openRouterID
        self.reasoning = reasoning
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(String.self, forKey: .value)
        let rawLabel = try container.decodeIfPresent(String.self, forKey: .label)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        label = (rawLabel?.isEmpty == false ? rawLabel : nil) ?? value
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
        contextLength = try container.decodeIfPresent(Int.self, forKey: .contextLength)
        openRouterID = try container.decodeIfPresent(String.self, forKey: .openRouterID)
        reasoning = try container.decodeIfPresent(ModelReasoningCapabilities.self, forKey: .reasoning)
            ?? ModelReasoningCapabilities()
    }
}

/// A Local server's `GET /v1/acp/agents/{agent}/models` (Go `acp.AgentModelCatalog`,
/// whose nil `models` slice arrives as `null`).
struct AgentModelCatalog: Decodable, Sendable {
    var models: [ModelCatalogEntry]?
}
