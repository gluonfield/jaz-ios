import SwiftUI

private final class MarkdownFindPassages {
    let values: [String]

    init(_ values: [String]) {
        self.values = values
    }
}

/// Text fragments in reading order. Searching each independently keeps
/// markup, link destinations and boundaries between unrelated cells out of Find.
enum MarkdownFindSource {
    private static let cache: NSCache<NSString, MarkdownFindPassages> = {
        let cache = NSCache<NSString, MarkdownFindPassages>()
        cache.countLimit = 800
        cache.totalCostLimit = 8 * 1_024 * 1_024
        return cache
    }()

    static func count(in source: String, query: FindQuery) -> Int {
        countMatches(in: passages(in: source), query: query)
    }

    static func passages(in source: String) -> [String] {
        guard !source.isEmpty else { return [] }
        let key = source as NSString
        if let cached = cache.object(forKey: key) { return cached.values }
        let values = MarkdownBlockParser.cachedParse(source).flatMap { passages(of: $0.kind) }
        cache.setObject(
            MarkdownFindPassages(values), forKey: key,
            cost: source.utf8.count + values.reduce(0) { $0 + $1.utf8.count + MemoryLayout<String>.stride }
        )
        return values
    }

    static func countMatches(in passages: [String], query: FindQuery) -> Int {
        passages.reduce(0) { $0 + query.ranges(in: $1).count }
    }

    static func passages(of kind: MarkdownBlock.Kind) -> [String] {
        switch kind {
        case let .prose(text), let .heading(_, text), let .quote(text):
            return [inline(text)]
        case let .list(list):
            return listPassages(list)
        case let .table(header, _, rows):
            return ([header] + rows).flatMap { $0.map(inline) }
        case let .code(language, code):
            if let embed = DocumentFileResolver.embed(language: language, code: code) {
                switch embed {
                case let .artifact(artifact): return [artifact.title]
                case let .map(map):
                    return [map.title] + map.places.flatMap { [$0.name, $0.address, $0.category, $0.note].compactMap { $0 } }
                }
            }
            return [codeLanguage(language), code]
        case let .math(expression):
            return [expression]
        case let .image(alt, _, title):
            return [alt, title].compactMap { $0?.nilIfEmpty }
        case let .footnotes(definitions):
            return definitions.map { inline(footnoteText($0)) }
        case .rule:
            return []
        }
    }

    static func listPassages(_ list: MarkdownListBlock) -> [String] {
        list.items.flatMap { [inline($0.text)] + $0.children.flatMap(listPassages) }
    }

    static func footnoteText(_ definition: MarkdownFootnoteDefinition) -> String {
        definition.text.isEmpty ? definition.label : definition.text
    }

    static func codeLanguage(_ language: String?) -> String {
        language?.trimmed.nilIfEmpty ?? "code"
    }

    static func inline(_ source: String) -> String {
        let linked = FileReferenceParser.markdownLinkifyFileReferences(in: source)
        return MentionCodec.decode(linked).map { segment in
            if segment.mention != nil { return segment.text }
            // Inline math keeps its source available to Find. If the source
            // contains a hit, the prose view displays it as text in place.
            return String(MarkdownInlineStyle.syntax(segment.text, baseURL: nil).characters)
        }.joined()
    }
}

/// Offset an existing row highlight across the same independent passages
/// used for discovery. A passage that has no hits needs no highlight state.
struct FindPassageCursor {
    var highlight: TextFindHighlight?

    mutating func take(_ passages: [String]) -> TextFindHighlight? {
        guard let current = highlight else { return nil }
        let count = MarkdownFindSource.countMatches(in: passages, query: current.matcher)
        highlight = current.offset(by: count)
        return count > 0 ? current : nil
    }

    mutating func take(_ passage: String) -> TextFindHighlight? {
        take([passage])
    }
}

extension FindExcerpt {
    static func make(in passages: [String], highlight: TextFindHighlight) -> Self? {
        var cursor = FindPassageCursor(highlight: highlight)
        var first: Self?
        for passage in passages {
            guard let offset = cursor.take(passage) else { continue }
            if offset.includesActive(in: offset.matcher.ranges(in: passage).count) {
                return make(in: passage, highlight: offset)
            }
            if first == nil {
                first = make(in: passage, highlight: offset)
            }
        }
        return first
    }
}

struct FindExcerptText: View {
    var excerpt: FindExcerpt
    var fontSize: CGFloat = 16

    var body: some View {
        SelectableText(text: excerpt.attributed(fontSize: fontSize))
    }
}
