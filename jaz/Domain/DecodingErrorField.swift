import Foundation

extension DecodingError {
    /// Where a response stopped making sense, as `events[101].artifact.title is missing`.
    /// Foundation's own description says only that data "is missing".
    nonisolated var fieldDescription: String {
        switch self {
        case let .keyNotFound(key, context):
            "\(Self.fieldPath(context.codingPath + [key])) is missing"
        case let .valueNotFound(_, context):
            "\(Self.fieldPath(context.codingPath)) is empty"
        case let .typeMismatch(_, context):
            "\(Self.fieldPath(context.codingPath)) has an unexpected type"
        case let .dataCorrupted(context):
            context.codingPath.isEmpty ? "it is not valid JSON" : "\(Self.fieldPath(context.codingPath)) is malformed"
        @unknown default:
            localizedDescription
        }
    }

    nonisolated private static func fieldPath(_ path: [CodingKey]) -> String {
        let joined = path.reduce(into: "") { text, key in
            if let index = key.intValue {
                text += "[\(index)]"
            } else {
                text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return joined.isEmpty ? "the response" : joined
    }
}
