import SwiftUI
import UIKit

enum MarkdownInlineStyle {
    private nonisolated static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    /// How a link looks wherever it is drawn. The primary colour is the ink
    /// colour, so a dotted line marks it, as on desktop without a tint; a
    /// softer ink keeps the line below the label. UIKit's copy of the line is
    /// built once, so identical text compares equal and keeps its selection.
    private static let linkStyle: AttributeContainer = {
        var style = AttributeContainer()
        style.foregroundColor = JazTheme.primary
        style.underlineStyle = Text.LineStyle(pattern: .dot, color: JazTheme.ink3)
        style.uiKit.underlineStyle = [.single, .patternDot]
        style.uiKit.underlineColor = UIColor(JazTheme.ink3)
        return style
    }()

    static func attributedString(
        _ source: String,
        fontSize: CGFloat,
        weight: Font.Weight = .regular,
        foreground: Color = JazTheme.ink,
        baseURL: URL? = nil
    ) -> AttributedString {
        styled(syntax(source, baseURL: baseURL), fontSize: fontSize, weight: weight, foreground: foreground)
    }

    static func styled(
        _ syntax: AttributedString,
        fontSize: CGFloat,
        weight: Font.Weight,
        foreground: Color
    ) -> AttributedString {
        var attributed = syntax
        apply(to: &attributed, fontSize: fontSize, weight: weight, foreground: foreground)
        return attributed
    }

    nonisolated static func syntax(_ source: String, baseURL: URL?) -> AttributedString {
        var attributed = parse(source, baseURL: baseURL)
        linkifyWebURLs(in: &attributed)
        if baseURL != nil {
            let links = attributed.runs.compactMap { run in run.link.map { (run.range, $0) } }
            for (range, url) in links where url.relativeString.hasPrefix("#") {
                attributed[range].link = URL(string: url.relativeString)
            }
        }
        return attributed
    }

    private nonisolated static func parse(_ source: String, baseURL: URL?) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            appliesSourcePositionAttributes: true
        )
        guard let parsed = try? AttributedString(markdown: source, options: options, baseURL: baseURL) else {
            return AttributedString(source)
        }
        guard parsed.runs.contains(where: { $0.link != nil }) else { return parsed }
        var result = AttributedString()
        for run in parsed.runs {
            guard !Task.isCancelled else { return AttributedString() }
            var fragment = AttributedString(parsed[run.range])
            // Foundation removes formatting inside link labels. Its source range
            // lets the same parser recover that label without reparsing link syntax.
            if let url = run.link,
               let position = run.markdownSourcePosition,
               let range = Range(position, in: source),
               var label = try? AttributedString(
                   markdown: linkLabelSource(in: source, range: range),
                   options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
               ),
               label.characters.elementsEqual(fragment.characters) {
                label.link = url
                label.markdownSourcePosition = position
                if let inheritedIntent = run.inlinePresentationIntent {
                    let labelRuns = label.runs.map { ($0.range, $0.inlinePresentationIntent) }
                    for (range, intent) in labelRuns {
                        label[range].inlinePresentationIntent = (intent ?? []).union(inheritedIntent)
                    }
                }
                fragment = label
            }
            result += fragment
        }
        return result
    }

    private nonisolated static func linkLabelSource(in source: String, range: Range<String.Index>) -> String {
        // Source positions omit the delimiters of code spans at a label's edges.
        // Include the complete backtick run so the canonical parser sees the span.
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower > source.startIndex && source[source.index(before: lower)] == "`" {
            lower = source.index(before: lower)
        }
        while upper < source.endIndex && source[upper] == "`" {
            upper = source.index(after: upper)
        }
        return String(source[lower..<upper])
    }

    private nonisolated static func linkifyWebURLs(in attributed: inout AttributedString) {
        let text = String(attributed.characters)
        guard text.contains("://") || text.range(of: "www.", options: .caseInsensitive) != nil else { return }
        let matches = linkDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        for match in matches {
            guard let url = match.url, FaviconSource.host(for: url) != nil,
                  let range = Range(match.range, in: text),
                  ["https://", "http://", "www."].contains(where: text[range].lowercased().hasPrefix),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else {
                continue
            }
            let attributedRange = lower..<upper
            guard attributed[attributedRange].runs.allSatisfy({
                $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true
            }) else {
                continue
            }
            attributed[attributedRange].link = url
        }
    }

    private static func apply(
        to attributed: inout AttributedString,
        fontSize: CGFloat,
        weight: Font.Weight,
        foreground: Color
    ) {
        let runs = attributed.runs.map { run in
            (
                range: run.range,
                intent: run.inlinePresentationIntent,
                link: run.link
            )
        }

        for run in runs {
            let isCode = run.intent?.contains(.code) == true
            let isEmphasized = run.intent?.contains(.emphasized) == true
            let isStrong = run.intent?.contains(.stronglyEmphasized) == true
            let isStruck = run.intent?.contains(.strikethrough) == true

            let fontWeight: Font.Weight = isCode ? (isStrong ? .semibold : .medium) : (isStrong ? .semibold : weight)
            var font = isCode
                ? JazFont.mono(max(10, fontSize - 1), weight: fontWeight)
                : JazFont.ui(fontSize, weight: fontWeight)
            var uiFont = isCode
                ? JazFont.uiMono(max(10, fontSize - 1), weight: fontWeight)
                : JazFont.uiFont(fontSize, weight: fontWeight)
            if isEmphasized {
                font = font.italic()
                let traits = uiFont.fontDescriptor.symbolicTraits.union(.traitItalic)
                if let italic = uiFont.fontDescriptor.withSymbolicTraits(traits) {
                    uiFont = UIFont(descriptor: italic, size: uiFont.pointSize)
                }
            }

            attributed[run.range].font = font
            attributed[run.range].uiKit.font = uiFont
            if run.link == nil {
                attributed[run.range].foregroundColor = foreground
            } else {
                attributed[run.range].mergeAttributes(linkStyle)
            }

            if isCode {
                attributed[run.range].backgroundColor = JazTheme.surface2
            }
            if isStruck {
                attributed[run.range].strikethroughStyle = .single
            }
        }
    }

    static func wordWrappedTokens(from attributed: AttributedString) -> [AttributedString] {
        guard !attributed.characters.isEmpty else { return [] }

        var tokens: [AttributedString] = []
        var tokenStart = attributed.startIndex
        var cursor = attributed.startIndex
        var sawNonWhitespace = false

        while cursor < attributed.endIndex {
            let character = attributed.characters[cursor]
            let next = attributed.index(afterCharacter: cursor)
            if character.isWhitespace {
                if sawNonWhitespace {
                    tokens.append(AttributedString(attributed[tokenStart..<next]))
                    tokenStart = next
                    sawNonWhitespace = false
                }
            } else {
                sawNonWhitespace = true
            }
            cursor = next
        }

        if tokenStart < attributed.endIndex {
            tokens.append(AttributedString(attributed[tokenStart..<attributed.endIndex]))
        }

        return tokens
    }
}
