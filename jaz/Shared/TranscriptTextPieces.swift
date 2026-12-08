import SwiftUI

/// Keeps one pathological paragraph, pasted prompt or code fence from
/// becoming one pathological text layout. The surrounding message owns copy
/// and selection of the original source across pieces.
struct TranscriptTextPieces<Content: View>: View {
    var text: String
    var alignment: TextAlignment = .leading
    var findHighlight: TextFindHighlight?
    @ViewBuilder var content: (String, TextFindHighlight?) -> Content

    @Environment(\.isInMarkdownViewport) private var inViewport
    @State private var prepared: [String] = []

    var body: some View {
        if text.utf8.count <= TranscriptTextBudget.inlineBytes {
            content(text, findHighlight)
        } else if text.utf8.count <= TranscriptTextBudget.backgroundParseBytes {
            rows(TranscriptTextBudget.pieces(text))
        } else {
            largeBody
                .task(id: text) {
                    guard let pieces = try? await MarkdownRenderWorker.shared.pieces(text),
                          !Task.isCancelled else { return }
                    prepared = pieces
                }
        }
    }

    @ViewBuilder
    private var largeBody: some View {
        if inViewport {
            rows(prepared)
        } else {
            MarkdownViewport { rows(prepared) }
        }
    }

    private func rows(_ pieces: [String]) -> some View {
        let offsets = occurrenceOffsets(in: pieces)
        return LazyVStack(alignment: alignment == .trailing ? .trailing : .leading, spacing: 0) {
            ForEach(pieces.indices, id: \.self) { index in
                content(pieces[index], findHighlight?.offset(by: offsets[index]))
            }
        }
    }

    private func occurrenceOffsets(in pieces: [String]) -> [Int] {
        guard let findHighlight else { return [] }
        var count = 0
        return pieces.map { piece in
            defer { count += TextFindHighlighter.occurrenceCount(in: piece, highlight: findHighlight) }
            return count
        }
    }
}

extension EnvironmentValues {
    @Entry var isInMarkdownViewport = false
}

/// A very large message has its own viewport, like a fenced code block.
/// This keeps the parent transcript from measuring the entire document to
/// determine one row's height.
struct MarkdownViewport<Content: View>: View {
    var following = false
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
        }
        .defaultScrollAnchor(following ? .bottom : .top, for: .initialOffset)
        .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        .frame(height: 420)
        .environment(\.isInMarkdownViewport, true)
    }
}
