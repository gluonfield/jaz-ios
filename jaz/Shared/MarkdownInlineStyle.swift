import SwiftUI

enum MarkdownInlineStyle {
    static func attributedString(
        _ source: String,
        fontSize: CGFloat,
        weight: Font.Weight = .regular,
        foreground: Color = JazTheme.ink
    ) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var attributed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        apply(to: &attributed, fontSize: fontSize, weight: weight, foreground: foreground)
        return attributed
    }

    static func attributedTokens(
        _ source: String,
        fontSize: CGFloat,
        weight: Font.Weight = .regular,
        foreground: Color = JazTheme.ink,
        findHighlight: TextFindHighlight?
    ) -> [AttributedString] {
        var attributed = attributedString(source, fontSize: fontSize, weight: weight, foreground: foreground)
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return wordWrappedTokens(from: attributed)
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

            var font = isCode
                ? JazFont.mono(max(10, fontSize - 1), weight: isStrong ? .semibold : .medium)
                : JazFont.ui(fontSize, weight: isStrong ? .semibold : weight)
            if isEmphasized {
                font = font.italic()
            }

            attributed[run.range].font = font
            attributed[run.range].foregroundColor = run.link == nil ? foreground : JazTheme.primaryStrong

            if run.link != nil {
                attributed[run.range].underlineStyle = .single
            }
            if isCode {
                attributed[run.range].backgroundColor = JazTheme.surface2
            }
            if isStruck {
                attributed[run.range].strikethroughStyle = .single
            }
        }
    }

    private static func wordWrappedTokens(from attributed: AttributedString) -> [AttributedString] {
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
