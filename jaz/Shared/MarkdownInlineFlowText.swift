import SwiftUI

struct MarkdownInlineContent {
    fileprivate var rows: [[MarkdownInlineFlowRun]]
    private(set) var containsMath: Bool

    static func parse(
        _ source: String,
        fontSize: CGFloat,
        weight: Font.Weight,
        foreground: Color,
        findHighlight: TextFindHighlight?
    ) -> MarkdownInlineContent {
        var containsMath = false
        var highlightCursor = MarkdownInlineHighlightCursor(findHighlight: findHighlight)
        var rows: [[MarkdownInlineFlowRun]] = []
        for row in source.components(separatedBy: .newlines) {
            rows.append(rowRuns(
                in: row,
                fontSize: fontSize,
                weight: weight,
                foreground: foreground,
                highlightCursor: &highlightCursor,
                containsMath: &containsMath
            ))
        }
        return MarkdownInlineContent(rows: rows, containsMath: containsMath)
    }

    private static func rowRuns(
        in source: String,
        fontSize: CGFloat,
        weight: Font.Weight,
        foreground: Color,
        highlightCursor: inout MarkdownInlineHighlightCursor,
        containsMath: inout Bool
    ) -> [MarkdownInlineFlowRun] {
        var runs: [MarkdownInlineFlowRun] = []
        var nextID = 0

        func append(_ kind: MarkdownInlineFlowRun.Kind) {
            runs.append(MarkdownInlineFlowRun(id: nextID, kind: kind))
            nextID += 1
        }

        func appendText(_ attributed: AttributedString) {
            guard !attributed.characters.isEmpty else { return }
            append(.text(attributed))
        }

        for segment in MentionCodec.decode(source) {
            if segment.mention != nil {
                var mention = MentionTextStyle.attributedToken(segment.text, fontSize: fontSize)
                TextFindHighlighter.apply(to: &mention, highlight: highlightCursor.highlight(for: segment.text))
                appendText(mention)
                continue
            }

            for inline in InlineMathSegmenter.parse(segment.text) {
                if inline.isMath {
                    containsMath = true
                    append(.math(MarkdownInlineMathRun(
                        expression: inline.text,
                        fontSize: fontSize,
                        foreground: foreground,
                        findHighlight: highlightCursor.highlight(for: inline.text)
                    )))
                } else {
                    let inlineHighlight = highlightCursor.highlight(for: inline.text)
                    for token in MarkdownInlineStyle.attributedTokens(
                        inline.text,
                        fontSize: fontSize,
                        weight: weight,
                        foreground: foreground,
                        findHighlight: inlineHighlight
                    ) {
                        appendText(token)
                    }
                }
            }
        }

        return runs
    }
}

private struct MarkdownInlineHighlightCursor {
    var findHighlight: TextFindHighlight?
    var occurrenceOffset = 0

    mutating func highlight(for text: String) -> TextFindHighlight? {
        defer {
            occurrenceOffset += TextFindHighlighter.occurrenceCount(in: text, highlight: findHighlight)
        }
        return findHighlight?.offset(by: occurrenceOffset)
    }
}

private struct InlineMathSegment: Hashable {
    var text: String
    var isMath: Bool
}

private enum InlineMathSegmenter {
    static func parse(_ source: String) -> [InlineMathSegment] {
        guard source.contains("\\(") else {
            return source.isEmpty ? [] : [InlineMathSegment(text: source, isMath: false)]
        }

        var segments: [InlineMathSegment] = []
        var plainStart = source.startIndex
        var cursor = source.startIndex
        var inInlineCode = false

        func appendPlain(upTo end: String.Index) {
            guard plainStart < end else { return }
            segments.append(InlineMathSegment(text: String(source[plainStart..<end]), isMath: false))
        }

        while cursor < source.endIndex {
            if source[cursor] == "`" {
                inInlineCode.toggle()
                cursor = source.index(after: cursor)
                continue
            }

            if !inInlineCode,
               source[cursor...].hasPrefix("\\(") {
                let expressionStart = source.index(cursor, offsetBy: 2)
                if let closeRange = source.range(of: "\\)", range: expressionStart..<source.endIndex) {
                    let expression = String(source[expressionStart..<closeRange.lowerBound]).trimmed
                    if !expression.isEmpty {
                        appendPlain(upTo: cursor)
                        segments.append(InlineMathSegment(text: expression, isMath: true))
                        cursor = closeRange.upperBound
                        plainStart = cursor
                        continue
                    }
                }
            }

            cursor = source.index(after: cursor)
        }

        appendPlain(upTo: source.endIndex)
        return segments
    }
}

private struct MarkdownInlineFlowRun: Identifiable {
    enum Kind {
        case text(AttributedString)
        case math(MarkdownInlineMathRun)
    }

    var id: Int
    var kind: Kind
}

private struct MarkdownInlineMathRun {
    var expression: String
    var fontSize: CGFloat
    var foreground: Color
    var findHighlight: TextFindHighlight?
}

struct MarkdownInlineFlowText: View {
    var content: MarkdownInlineContent
    var frameAlignment: Alignment
    var textAlignment: TextAlignment
    var openURL: (URL) -> Bool

    var body: some View {
        VStack(alignment: textAlignment.horizontalAlignment, spacing: 4) {
            ForEach(content.rows.indices, id: \.self) { rowIndex in
                FlowLayout(
                    spacing: 0,
                    lineSpacing: 4,
                    horizontalAlignment: textAlignment.flowLayoutAlignment
                ) {
                    ForEach(content.rows[rowIndex]) { run in
                        inlineView(for: run)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .environment(\.openURL, OpenURLAction { url in
            if openURL(url) {
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder
    private func inlineView(for run: MarkdownInlineFlowRun) -> some View {
        switch run.kind {
        case let .text(attributed):
            Text(attributed)
                .lineSpacing(4)
        case let .math(math):
            NativeLatexText(
                latex: math.expression,
                fontSize: math.fontSize,
                mode: .inline,
                textColor: math.foreground
            )
            .padding(.horizontal, 1)
            .background {
                if let highlightColor = markdownMathHighlightColor(
                    expression: math.expression,
                    findHighlight: math.findHighlight
                ) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(highlightColor)
                }
            }
            .accessibilityLabel(math.expression)
        }
    }
}

private extension TextAlignment {
    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }

    var flowLayoutAlignment: FlowLayoutHorizontalAlignment {
        switch self {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }
}
