import Foundation
import SwiftUI

struct StreamingMarkdownText: View {
    var chunks: [String]
    var tail: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var documentCards = false
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(renderSegments) { segment in
                MarkdownText(
                    text: segment.text,
                    fontSize: fontSize,
                    findHighlight: segment.findHighlight,
                    documentCards: documentCards,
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
