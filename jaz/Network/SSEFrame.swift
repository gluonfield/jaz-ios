import Foundation

nonisolated struct SSEReplay<Event>: Sendable {
    var afterSeq: Int
    var sequence: @Sendable (Event) -> Int?
}

/// Canonical streams checkpoint only complete, numbered SSE records.
nonisolated struct SSEFrame {
    struct Message {
        var id: Int?
        var data: String
    }

    private var lineBytes: [UInt8] = []
    private var id: Int?
    private var data: [String] = []

    mutating func consume(_ byte: UInt8) throws -> Message? {
        guard byte == 10 else {
            lineBytes.append(byte)
            return nil
        }
        if lineBytes.last == 13 { lineBytes.removeLast() }
        let line = String(decoding: lineBytes, as: UTF8.self)
        lineBytes.removeAll(keepingCapacity: true)
        return try consumeLine(line)
    }

    private mutating func consumeLine(_ line: String) throws -> Message? {
        if line.isEmpty {
            defer {
                id = nil
                data.removeAll(keepingCapacity: true)
            }
            guard !data.isEmpty else { return nil }
            return Message(id: id, data: data.joined(separator: "\n"))
        }
        if let payload = sseDataPayload(from: line) {
            data.append(payload)
        } else if line.hasPrefix("id:") {
            guard let value = Int(line.dropFirst(3).trimmingCharacters(in: .whitespaces)), value > 0 else {
                throw APIError.invalidResponse
            }
            id = value
        }
        return nil
    }
}
