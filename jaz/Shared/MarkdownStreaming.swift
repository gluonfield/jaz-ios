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
    @Environment(\.messageText) private var messageText

    var body: some View {
        let length = chunks.reduce(tail.utf8.count) { $0 + $1.utf8.count }
        // Nothing of a reply that appears while the reader watches was there before.
        let lengthBefore = lengthAtFirst ?? (showsArrivals ? 0 : length)
        let arriving = streaming && length > lengthBefore
        return Group {
            if length > TranscriptTextBudget.documentBytes {
                LongMessagePreview(excerpt: excerpt, fontSize: fontSize) {
                    let source = messageText ?? chunks.joined() + tail
                    MarkdownReaderSheet(source: source, startsAtBottom: streaming) {
                        MarkdownText(
                            text: source,
                            fontSize: fontSize,
                            findHighlight: findHighlight,
                            documentCards: documentCards,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    segments(arriving: arriving)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.streamReveal, arriving && !reduceMotion ? .words : nil)
        .onAppear { lengthAtFirst = lengthBefore }
    }

    private var excerpt: String {
        if !streaming {
            return MessageReply.excerpt(messageText ?? chunks.first ?? tail)
        }
        let latest = tail.contains(where: { !$0.isWhitespace }) ? tail : chunks.last ?? tail
        let suffix = latest.suffix(500)
        return (suffix.startIndex == latest.startIndex ? "" : "…") + suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func segments(arriving: Bool) -> some View {
        ForEach(renderSegments()) { segment in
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

    private func renderSegments() -> [StreamingMarkdownRenderSegment] {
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
