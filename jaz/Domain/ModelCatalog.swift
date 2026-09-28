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
}

struct ModelCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    var value: String
    var label: String
    var aliases: [String]?
    var description: String?
    var contextLength: Int?
    var openRouterID: String?
    var reasoning: ModelReasoningCapabilities

    var id: String { value }

    enum CodingKeys: String, CodingKey {
        case value
        case label
        case aliases
        case description
        case contextLength = "context_length"
        case openRouterID = "openrouter_id"
        case reasoning
    }
}
