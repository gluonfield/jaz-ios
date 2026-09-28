import SwiftUI

func highlightedInlineText(
    _ text: String,
    font: Font,
    color: Color,
    findHighlight: TextFindHighlight?
) -> AttributedString {
    var attributed = AttributedString(text)
    attributed.font = font
    attributed.foregroundColor = color
    TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
    return attributed
}

func containsFindQuery(_ text: String, highlight: TextFindHighlight?) -> Bool {
    guard let query = highlight?.query.trimmed, !query.isEmpty else { return false }
    return text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}

func findSnippet(in text: String, query: String, context: Int) -> String? {
    let trimmedQuery = query.trimmed
    guard !trimmedQuery.isEmpty,
          let range = text.range(of: trimmedQuery, options: [.caseInsensitive, .diacriticInsensitive]) else {
        return nil
    }

    let lower = text.index(range.lowerBound, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
    let upper = text.index(range.upperBound, offsetBy: context, limitedBy: text.endIndex) ?? text.endIndex
    let prefix = lower > text.startIndex ? "..." : ""
    let suffix = upper < text.endIndex ? "..." : ""
    return prefix + String(text[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
}

enum FindMatchState: Equatable {
    case none
    case passive
    case active
}

struct FindMatchHighlight: ViewModifier {
    var state: FindMatchState

    func body(content: Content) -> some View {
        content
            .background {
                if state != .none {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(fill)
                        .padding(-6)
                }
            }
            .overlay {
                if state != .none {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .strokeBorder(stroke, lineWidth: state == .active ? 1.25 : 0.75)
                        .padding(-6)
                }
            }
            .animation(.easeOut(duration: 0.16), value: state)
    }

    private var fill: Color {
        switch state {
        case .none: .clear
        case .passive: JazTheme.accentSoft.opacity(0.42)
        case .active: JazTheme.primarySoft.opacity(0.78)
        }
    }

    private var stroke: Color {
        switch state {
        case .none: .clear
        case .passive: JazTheme.accent.opacity(0.24)
        case .active: JazTheme.primary.opacity(0.58)
        }
    }
}
