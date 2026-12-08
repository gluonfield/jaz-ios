import Foundation
import SwiftUI

struct StreamingMarkdownText: View {
    var chunks: [String]
    var tail: String
    /// The reply may still be arriving. Once it grows, its unfinished end is
    /// held back or closed and what it adds fades in. Text that is there when
    /// its transcript opens is drawn at once; a reply that begins in an open
    /// transcript fades in from its first word.
    var streaming = false
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var documentCards = false
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.showsArrivals) private var showsArrivals
    @State private var lengthAtFirst: Int?
    @State private var projection = StreamingMarkdownProjection()

    var body: some View {
        let length = chunks.reduce(tail.utf8.count) { $0 + $1.utf8.count }
        // Nothing of a reply that appears while the reader watches was there before.
        let lengthBefore = lengthAtFirst ?? (showsArrivals ? 0 : length)
        let arriving = streaming && length > lengthBefore
        let projected = chunks.isEmpty && (streaming || projection.hasSource) && length > TranscriptTextBudget.backgroundParseBytes
            ? projection.value(for: tail)
            : nil
        let renderChunks = projected?.chunks ?? chunks
        let renderTail = projected?.tail ?? tail
        return Group {
            if length > TranscriptTextBudget.backgroundParseBytes, !renderChunks.isEmpty {
                MarkdownViewport(following: streaming) {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        segments(chunks: renderChunks, tail: renderTail, arriving: arriving)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    segments(chunks: renderChunks, tail: renderTail, arriving: arriving)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.streamReveal, arriving && !reduceMotion ? .words : nil)
        .onAppear { lengthAtFirst = lengthBefore }
    }

    private func segments(chunks: [String], tail: String, arriving: Bool) -> some View {
        ForEach(renderSegments(chunks: chunks, tail: tail)) { segment in
            MarkdownText(
                text: segment.text,
                fontSize: fontSize,
                findHighlight: segment.findHighlight,
                documentCards: documentCards,
                repairingTail: arriving && segment.id == chunks.count,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        }
    }

    private func renderSegments(chunks: [String], tail: String) -> [StreamingMarkdownRenderSegment] {
        var segments: [StreamingMarkdownRenderSegment] = []
        var occurrenceOffset = 0

        func append(id: Int, text: String) {
            let segmentHighlight = findHighlight?.offset(by: occurrenceOffset)
            segments.append(StreamingMarkdownRenderSegment(id: id, text: text, findHighlight: segmentHighlight))
            if findHighlight != nil {
                occurrenceOffset += TextFindHighlighter.occurrenceCount(in: text, highlight: findHighlight)
            }
        }

        for index in chunks.indices {
            append(id: index, text: chunks[index])
        }
        if tail.contains(where: { !$0.isWhitespace }) {
            append(id: chunks.count, text: tail)
        }
        return segments
    }
}

private struct StreamingMarkdownRenderSegment: Identifiable {
    /// Its place in the reply, which the end keeps once it settles, so its
    /// views carry on instead of being drawn again.
    var id: Int
    var text: String
    var findHighlight: TextFindHighlight?
}
