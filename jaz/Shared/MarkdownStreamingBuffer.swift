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
        var openFence: MarkdownCodeFence?

        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = String(text[lineStart..<lineEnd])
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hasNewline = lineEnd < text.endIndex
            let nextLineStart = hasNewline ? text.index(after: lineEnd) : text.endIndex

            if let fence = openFence {
                if fence.isClosed(by: trimmed) {
                    openFence = nil
                    if hasNewline {
                        latest = nextLineStart
                    }
                }
            } else if let fence = MarkdownCodeFence.opening(from: trimmed) {
                openFence = fence
            } else if trimmed.isEmpty, hasNewline {
                latest = nextLineStart
            }

            guard hasNewline else { break }
            lineStart = nextLineStart
        }

        return latest
    }
}
