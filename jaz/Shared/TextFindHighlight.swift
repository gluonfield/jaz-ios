import SwiftUI

nonisolated struct FindQuery: Hashable, Sendable {
    private static let invisibleScalars = CharacterSet.whitespacesAndNewlines
        .union(.nonBaseCharacters)
        .union(.controlCharacters)

    let text: String
    private let hasVisibleBase: Bool

    init(_ text: String) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        hasVisibleBase = self.text.unicodeScalars.contains { !Self.invisibleScalars.contains($0) }
    }

    var isEmpty: Bool { text.isEmpty }

    func ranges(in source: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        forEachRange(in: source) { ranges.append($0) }
        return ranges
    }

    func count(in source: String) -> Int {
        var count = 0
        forEachRange(in: source) { _ in count += 1 }
        return count
    }

    func count(in passages: [String]) -> Int {
        passages.reduce(0) { $0 + count(in: $1) }
    }

    private func forEachRange(in source: String, visit: (Range<String.Index>) -> Void) {
        guard hasVisibleBase else { return }
        let utf16 = source as NSString
        var start = 0
        while start < utf16.length {
            let match = utf16.range(
                of: text,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: NSRange(location: start, length: utf16.length - start)
            )
            guard match.location != NSNotFound, match.length > 0 else { break }
            // Text layout highlights whole graphemes, including emoji joined
            // by a ZWJ. Do not count parts of the same glyph as separate hits.
            let glyphs = utf16.rangeOfComposedCharacterSequences(for: match)
            guard NSMaxRange(glyphs) > start else { break }
            if let range = Range(glyphs, in: source) {
                visit(range)
            }
            start = NSMaxRange(glyphs)
        }
    }
}

nonisolated struct TextFindHighlight: Hashable, Sendable {
    var query: String
    var active: Bool
    var activeOccurrence: Int?
    var occurrenceOffset = 0
    var target: ThreadFindTarget?

    var matcher: FindQuery { FindQuery(query) }

    var localOccurrence: Int? {
        guard active else { return nil }
        return (activeOccurrence ?? occurrenceOffset) - occurrenceOffset
    }

    func offset(by count: Int) -> Self {
        var copy = self
        copy.occurrenceOffset += count
        return copy
    }

    func includesActive(in count: Int) -> Bool {
        localOccurrence.map { (0..<count).contains($0) } ?? false
    }
}

struct ThreadFindAttribute: AttributedStringKey {
    typealias Value = ThreadFindTarget
    static let name = "jaz.threadFindTarget"
}

enum TextFindHighlighter {
    static func apply(to attributed: inout AttributedString, highlight: TextFindHighlight?) {
        guard let highlight else { return }
        let source = String(attributed.characters)
        for (index, range) in highlight.matcher.ranges(in: source).enumerated() {
            paint(&attributed, range: range, highlight: highlight, index: index)
        }
    }

    static func paint(
        _ attributed: inout AttributedString,
        range: Range<String.Index>,
        highlight: TextFindHighlight,
        index: Int
    ) {
        guard let span = Range(range, in: attributed) else { return }
        let active = highlight.active && (highlight.activeOccurrence == nil || highlight.localOccurrence == index)
        attributed[span].backgroundColor = backgroundColor(active: active)
        if active, let target = highlight.target {
            attributed[span][ThreadFindAttribute.self] = target
        }
    }

    static func occurrenceCount(in text: String, highlight: TextFindHighlight?) -> Int {
        highlight?.matcher.count(in: text) ?? 0
    }

    static func contains(in text: String, highlight: TextFindHighlight?) -> Bool {
        occurrenceCount(in: text, highlight: highlight) > 0
    }

    static func backgroundColor(in text: String, highlight: TextFindHighlight?) -> Color? {
        guard let highlight else { return nil }
        let count = occurrenceCount(in: text, highlight: highlight)
        guard count > 0 else { return nil }
        return backgroundColor(active: highlight.includesActive(in: count))
    }

    static func occurrenceCount(in text: String, query: String) -> Int {
        FindQuery(query).count(in: text)
    }

    static func backgroundColor(active: Bool) -> Color {
        active ? JazTheme.accent.opacity(0.52) : JazTheme.accentSoft.opacity(0.78)
    }
}

/// A bounded, match-centred window for content with a transcript preview.
struct FindExcerpt {
    let source: String
    let range: Range<String.Index>
    let highlight: TextFindHighlight
    let matches: [NSRange]

    var text: String {
        let leading = range.lowerBound > source.startIndex ? "…" : ""
        let trailing = range.upperBound < source.endIndex ? "…" : ""
        return leading + source[range] + trailing
    }

    static func make(in source: String, highlight: TextFindHighlight, context: Int = 120) -> Self? {
        let matches = highlight.matcher.ranges(in: source)
        guard !matches.isEmpty else { return nil }
        let selected = highlight.localOccurrence ?? -1
        let index = matches.indices.contains(selected) ? selected : 0
        let match = matches[index]
        var lower = source.index(match.lowerBound, offsetBy: -context, limitedBy: source.startIndex) ?? source.startIndex
        var upper = source.index(match.upperBound, offsetBy: context, limitedBy: source.endIndex) ?? source.endIndex
        // Keep the excerpt aligned with whole occurrences, even when the
        // query overlaps itself or there are repeated hits near either edge.
        if let clipped = matches.last(where: { $0.lowerBound < lower && $0.upperBound > lower }) {
            lower = clipped.upperBound
        }
        if let clipped = matches.first(where: { $0.lowerBound < upper && $0.upperBound > upper }) {
            upper = clipped.lowerBound
        }
        let before = matches.prefix { $0.upperBound <= lower }.count
        let start = lower.utf16Offset(in: source)
        let shift = (lower == source.startIndex ? 0 : 1) - start
        let visible = matches.dropFirst(before).prefix { $0.upperBound <= upper }.map { match in
            let range = NSRange(match, in: source)
            return NSRange(location: range.location + shift, length: range.length)
        }
        return Self(source: source, range: lower..<upper, highlight: highlight.offset(by: before), matches: visible)
    }

    func attributed(fontSize: CGFloat) -> AttributedString {
        var value = AttributedString(text)
        value.uiKit.font = JazFont.uiFont(fontSize)
        return applying(to: value)
    }

    func applying(to styled: AttributedString) -> AttributedString {
        var value = styled
        let source = text
        for (index, match) in matches.enumerated() {
            if let range = Range(match, in: source) {
                TextFindHighlighter.paint(&value, range: range, highlight: highlight, index: index)
            }
        }
        return value
    }
}
