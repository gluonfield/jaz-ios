import Foundation

enum MarkdownStreamingBuffer {
    static func append(_ delta: String, to tail: String) -> (chunks: [String], tail: String) {
        guard !delta.isEmpty else { return ([], tail) }
        let combined = tail + delta
        guard let split = latestSafeSplit(in: combined) else {
            return ([], combined)
        }

        let chunk = String(combined[..<split])
        let nextTail = String(combined[split...])
        return chunk.trimmed.isEmpty ? ([], nextTail) : ([chunk], nextTail)
    }

    private static func latestSafeSplit(in text: String) -> String.Index? {
        var latest: String.Index?
        var lineStart = text.startIndex
        var fences = MarkdownFenceTracker()

        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = String(text[lineStart..<lineEnd])
            let hasNewline = lineEnd < text.endIndex
            let nextLineStart = hasNewline ? text.index(after: lineEnd) : text.endIndex

            switch fences.advance(line: line) {
            case .closed where hasNewline:
                latest = nextLineStart
            case .outside where hasNewline && line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                latest = nextLineStart
            case .opened, .inside, .closed, .outside:
                break
            }

            guard hasNewline else { break }
            lineStart = nextLineStart
        }

        return latest
    }
}
