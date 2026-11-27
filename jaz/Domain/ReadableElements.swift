import Foundation
import os

nonisolated private let readableElementsLog = Logger(subsystem: "jaz.ios", category: "TranscriptDecoding")

/// An array from the backend that keeps the elements this build can read.
/// The live stream already skips an event it cannot read, so history does
/// too: a shape newer than the app costs that one row, never the whole thread.
@propertyWrapper
nonisolated struct ReadableElements<Element: Codable>: Codable {
    var wrappedValue: [Element]?

    init(wrappedValue: [Element]?) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            do {
                elements.append(try container.decode(Element.self))
            } catch let error as DecodingError {
                // A failed decode leaves the container on the same element.
                _ = try container.decode(UnreadElement.self)
                readableElementsLog.error("skipped \(String(describing: Element.self), privacy: .public): \(error.fieldDescription, privacy: .public)")
            }
        }
        wrappedValue = elements
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension ReadableElements: Sendable where Element: Sendable {}

/// Consumes one element of any shape, object or not, without reading it.
nonisolated private struct UnreadElement: Decodable {
    init(from decoder: Decoder) {}
}

extension KeyedDecodingContainer {
    /// Synthesized decoding asks for a wrapped property even when its key
    /// is absent; an absent array is nil, as for any optional.
    nonisolated func decode<Element>(_ type: ReadableElements<Element>.Type, forKey key: Key) throws -> ReadableElements<Element> {
        try decodeIfPresent(type, forKey: key) ?? ReadableElements(wrappedValue: nil)
    }
}
