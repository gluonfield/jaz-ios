import Foundation
import SwiftUI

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
        var inFence = false

        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = String(text[lineStart..<lineEnd])
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hasNewline = lineEnd < text.endIndex
            let nextLineStart = hasNewline ? text.index(after: lineEnd) : text.endIndex

            if trimmed.hasPrefix("```") {
                inFence.toggle()
                if !inFence, hasNewline {
                    latest = nextLineStart
                }
            } else if !inFence, trimmed.isEmpty, hasNewline {
                latest = nextLineStart
            }

            guard hasNewline else { break }
            lineStart = nextLineStart
        }

        return latest
    }
}

struct StreamingMarkdownText: View {
    var chunks: [String]
    var tail: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(renderSegments) { segment in
                MarkdownText(
                    text: segment.text,
                    fontSize: fontSize,
                    findHighlight: segment.findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var renderSegments: [StreamingMarkdownRenderSegment] {
        var segments: [StreamingMarkdownRenderSegment] = []
        var occurrenceOffset = 0

        func append(id: String, text: String) {
            let segmentHighlight = findHighlight?.offset(by: occurrenceOffset)
            segments.append(StreamingMarkdownRenderSegment(id: id, text: text, findHighlight: segmentHighlight))
            if findHighlight != nil {
                occurrenceOffset += TextFindHighlighter.occurrenceCount(in: text, highlight: findHighlight)
            }
        }

        for index in chunks.indices {
            append(id: "chunk-\(index)", text: chunks[index])
        }
        if !tail.trimmed.isEmpty {
            append(id: "tail-\(chunks.count)", text: tail)
        }
        return segments
    }
}

private struct StreamingMarkdownRenderSegment: Identifiable {
    var id: String
    var text: String
    var findHighlight: TextFindHighlight?
}
