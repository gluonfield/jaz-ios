import Foundation

/// Finds stable Markdown boundaries once, including fences split across
/// deliveries. An unfinished fence or paragraph can span the whole reply.
nonisolated struct MarkdownStreamingBuffer: Hashable, Sendable {
    private(set) var chunks: [String] = []
    private(set) var tail = ""
    private var lineStart = 0
    private var scanned = 0
    private var fences = MarkdownFenceTracker()

    mutating func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        tail += delta
        let bytes = tail.utf8
        var cursor = bytes.index(bytes.startIndex, offsetBy: scanned)
        var start = bytes.index(bytes.startIndex, offsetBy: lineStart)
        var stableEnd = bytes.startIndex
        let scalars = tail.unicodeScalars

        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            let next = scalars.index(after: cursor)
            if !CharacterSet.newlines.contains(scalar) {
                cursor = next
                continue
            }

            // Wait for LF when a split delivery ends with CR.
            if scalar == "\r", next == scalars.endIndex { break }
            let end = scalar == "\r" && scalars[next] == "\n" ? scalars.index(after: next) : next
            let line = String(scalars[start..<cursor])
            switch fences.advance(line: line) {
            case .closed:
                stableEnd = end
            case .outside where line.allSatisfy(\.isWhitespace):
                stableEnd = end
            case .opened, .inside, .outside:
                break
            }
            start = end
            cursor = end
        }

        scanned = bytes.distance(from: bytes.startIndex, to: cursor)
        lineStart = bytes.distance(from: bytes.startIndex, to: start)
        guard stableEnd > bytes.startIndex else { return }
        let removed = bytes.distance(from: bytes.startIndex, to: stableEnd)
        let chunk = String(scalars[..<stableEnd])
        if !chunk.allSatisfy(\.isWhitespace) {
            chunks.append(chunk)
        }
        tail = String(scalars[stableEnd...])
        scanned -= removed
        lineStart -= removed
    }
}


/// An ACP row receives accumulated snapshots. Reuse the buffer across
/// appends and rebuild when a backend replaces the row's text.
final class StreamingMarkdownProjection {
    private var source = ""
    private var buffer = MarkdownStreamingBuffer()

    var hasSource: Bool { !source.isEmpty }

    func value(for text: String) -> MarkdownStreamingBuffer {
        guard text != source else { return buffer }
        if text.utf8.starts(with: source.utf8) {
            let delta = text.utf8.dropFirst(source.utf8.count)
            buffer.append(String(decoding: delta, as: UTF8.self))
        } else {
            buffer = MarkdownStreamingBuffer()
            buffer.append(text)
        }
        source = text
        return buffer
    }
}
