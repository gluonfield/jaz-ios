import Foundation

/// A render unit bounds the work done by inline Markdown, TextKit and syntax
/// highlighting in one layout pass. Keep source intact for Copy Message.
nonisolated enum TranscriptTextBudget {
    static let inlineBytes = 4_096
    static let backgroundParseBytes = 16_384

    static func pieces(_ source: String) -> [String] {
        guard source.utf8.count > inlineBytes else { return [source] }
        var pieces: [String] = []
        var start = source.startIndex
        while start < source.endIndex {
            guard !Task.isCancelled else { return [] }
            var end = start
            var lineBreak: String.Index?
            var wordBreak: String.Index?
            var remaining = inlineBytes
            while end < source.endIndex, remaining > 0 {
                let character = source[end]
                remaining -= character.utf8.count
                end = source.index(after: end)
                if character.isNewline { lineBreak = end }
                if character.isWhitespace { wordBreak = end }
            }
            if end < source.endIndex {
                let halfway = inlineBytes / 2
                if let lineBreak, source[start..<lineBreak].utf8.count >= halfway {
                    end = lineBreak
                } else if let wordBreak, source[start..<wordBreak].utf8.count >= halfway {
                    end = wordBreak
                }
            }
            pieces.append(String(source[start..<end]))
            start = end
        }
        return pieces
    }
}

/// One large parse at a time, beside the UI. View task cancellation also
/// cancels queued requests and tells a running block parse to stop.
actor MarkdownRenderWorker {
    static let shared = MarkdownRenderWorker()

    func parse(_ source: String) throws -> [MarkdownBlock] {
        try Task.checkCancellation()
        let blocks = autoreleasepool { MarkdownBlockParser.parse(source) }
        try Task.checkCancellation()
        return blocks
    }

    func pieces(_ source: String) throws -> [String] {
        try Task.checkCancellation()
        let pieces = TranscriptTextBudget.pieces(source)
        try Task.checkCancellation()
        return pieces
    }
}
