import SwiftUI
import UIKit

private let markdownCodeBlockMaxHeight: CGFloat = 360

struct MarkdownText: View {
    var text: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(MarkdownBlockParser.cachedParse(text)) { block in
                switch block.kind {
                case let .prose(value):
                    MarkdownProseText(
                        text: value,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case let .code(language, value):
                    MarkdownCodeBlock(language: language, code: value, findHighlight: findHighlight)
                case let .math(value):
                    MarkdownMathBlock(expression: value, findHighlight: findHighlight)
                case let .heading(level, value):
                    MarkdownHeading(
                        level: level,
                        text: value,
                        baseFontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case let .list(block):
                    MarkdownList(
                        items: block.items,
                        orderedStart: block.orderedStart,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case let .quote(value):
                    MarkdownQuote(
                        text: value,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case .rule:
                    MarkdownRule()
                case let .table(header, alignments, rows):
                    MarkdownTable(
                        header: header,
                        alignments: alignments,
                        rows: rows,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case let .image(alt, source, title):
                    MarkdownImageBlock(
                        alt: alt,
                        source: source,
                        title: title,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                case let .footnotes(definitions):
                    MarkdownFootnoteList(
                        definitions: definitions,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BoundedMarkdownText: View {
    var text: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        MarkdownText(
            text: text,
            fontSize: fontSize,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownFootnoteDefinition: Identifiable, Hashable {
    var number: Int
    var label: String
    var text: String

    var id: String { "\(number):\(label)" }
}

private struct MarkdownListItem: Hashable {
    var text: String
    var taskState: Bool?
    var children: [MarkdownListBlock] = []
}

private struct MarkdownListBlock: Hashable {
    var orderedStart: Int?
    var items: [MarkdownListItem]
}

private enum MarkdownTableAlignment: Hashable {
    case leading
    case center
    case trailing

    var frameAlignment: Alignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

private struct MarkdownBlock: Identifiable {
    enum Kind {
        case prose(String)
        case code(language: String?, String)
        case math(String)
        case heading(level: Int, String)
        case list(MarkdownListBlock)
        case quote(String)
        case rule
        case table(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
        case image(alt: String, source: String, title: String?)
        case footnotes([MarkdownFootnoteDefinition])
    }

    let id: Int
    let kind: Kind
}

private final class MarkdownBlockCacheEntry {
    let blocks: [MarkdownBlock]

    init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }
}

private final class MarkdownAttributedCacheEntry {
    let value: AttributedString

    init(value: AttributedString) {
        self.value = value
    }
}

private final class MarkdownBlockCacheKey: NSObject {
    let text: String
    private let storedHash: Int

    init(text: String) {
        self.text = text
        var hasher = Hasher()
        hasher.combine(text)
        storedHash = hasher.finalize()
    }

    override var hash: Int { storedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MarkdownBlockCacheKey else { return false }
        return text == other.text
    }
}

private final class MarkdownAttributedCacheKey: NSObject {
    let text: String
    let styleSignature: String
    let skillSignature: String
    private let storedHash: Int

    init(text: String, styleSignature: String, skillSignature: String) {
        self.text = text
        self.styleSignature = styleSignature
        self.skillSignature = skillSignature
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(styleSignature)
        hasher.combine(skillSignature)
        storedHash = hasher.finalize()
    }

    override var hash: Int { storedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MarkdownAttributedCacheKey else { return false }
        return text == other.text &&
            styleSignature == other.styleSignature &&
            skillSignature == other.skillSignature
    }
}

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
}

private enum MarkdownProseAttributedCache {
    private static let cache: NSCache<MarkdownAttributedCacheKey, MarkdownAttributedCacheEntry> = {
        let cache = NSCache<MarkdownAttributedCacheKey, MarkdownAttributedCacheEntry>()
        cache.countLimit = 1_600
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func value(
        text: String,
        styleSignature: String,
        skillSignature: String,
        build: () -> AttributedString
    ) -> AttributedString {
        let key = MarkdownAttributedCacheKey(
            text: text,
            styleSignature: styleSignature,
            skillSignature: skillSignature
        )
        if let cached = cache.object(forKey: key) {
            return cached.value
        }

        let value = build()
        cache.setObject(
            MarkdownAttributedCacheEntry(value: value),
            forKey: key,
            cost: max(1, text.utf16.count * 4)
        )
        return value
    }
}

private enum MarkdownBlockParser {
    private static let cache: NSCache<MarkdownBlockCacheKey, MarkdownBlockCacheEntry> = {
        let cache = NSCache<MarkdownBlockCacheKey, MarkdownBlockCacheEntry>()
        cache.countLimit = 700
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func cachedParse(_ text: String) -> [MarkdownBlock] {
        let key = MarkdownBlockCacheKey(text: text)
        if let cached = cache.object(forKey: key) {
            return cached.blocks
        }
        let blocks = parse(text)
        cache.setObject(
            MarkdownBlockCacheEntry(blocks: blocks),
            forKey: key,
            cost: parseCost(text: text, blocks: blocks)
        )
        return blocks
    }

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var codeLanguage: String?
        var inFence = false
        // Footnotes always involve a `[^` marker. When the document has none —
        // the common case for chat prose — extractFootnotes is a no-op that just
        // copies every line back, so skip its full-document scan entirely.
        let extractedFootnotes: (lines: [String], definitions: [ExtractedFootnote], referenceNumbers: [String: Int])
        if text.contains("[^") {
            extractedFootnotes = extractFootnotes(from: text.components(separatedBy: .newlines))
        } else {
            extractedFootnotes = (lines: text.components(separatedBy: .newlines), definitions: [], referenceNumbers: [:])
        }
        let lines = extractedFootnotes.lines
        let footnoteReferences = extractedFootnotes.referenceNumbers
        var index = 0

        func append(_ kind: MarkdownBlock.Kind) {
            blocks.append(MarkdownBlock(id: blocks.count, kind: kind))
        }

        func displayText(_ value: String) -> String {
            replaceFootnoteReferences(in: value, references: footnoteReferences)
        }

        func flushProse() {
            let value = proseLines.joined(separator: "\n").trimmed
            guard !value.isEmpty else {
                proseLines.removeAll()
                return
            }
            append(.prose(displayText(value)))
            proseLines.removeAll()
        }

        func flushCode() {
            let value = codeLines.joined(separator: "\n")
            append(.code(language: codeLanguage, value))
            codeLines.removeAll()
            codeLanguage = nil
        }

        while index < lines.count {
            let line = lines[index]
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("```") {
                if inFence {
                    flushCode()
                    inFence = false
                } else {
                    flushProse()
                    inFence = true
                    let language = String(trimmedLine.dropFirst(3)).trimmed
                    codeLanguage = language.isEmpty ? nil : language
                }
                index += 1
                continue
            }

            if inFence {
                codeLines.append(line)
                index += 1
                continue
            }

            if trimmedLine.isEmpty {
                flushProse()
                index += 1
                continue
            }

            if let math = parseMathBlock(lines: lines, index: index) {
                flushProse()
                append(.math(math.text))
                index = math.nextIndex
                continue
            }

            if let table = parseTable(lines: lines, index: index) {
                flushProse()
                append(.table(
                    header: table.header.map(displayText),
                    alignments: table.alignments,
                    rows: table.rows.map { $0.map(displayText) }
                ))
                index = table.nextIndex
                continue
            }

            if let image = parseImage(trimmedLine) {
                flushProse()
                append(.image(
                    alt: displayText(image.alt),
                    source: image.source,
                    title: image.title.map(displayText)
                ))
                index += 1
                continue
            }

            if let heading = parseHeading(trimmedLine) {
                flushProse()
                append(.heading(level: heading.level, displayText(heading.text)))
                index += 1
                continue
            }

            if isRule(trimmedLine) {
                flushProse()
                append(.rule)
                index += 1
                continue
            }

            if let quote = parseQuote(lines: lines, index: index) {
                flushProse()
                append(.quote(displayText(quote.text)))
                index = quote.nextIndex
                continue
            }

            if let list = parseList(lines: lines, index: index) {
                flushProse()
                append(.list(replaceFootnoteReferences(in: list.block, references: footnoteReferences)))
                index = list.nextIndex
                continue
            }

            proseLines.append(line)
            index += 1
        }

        if inFence {
            flushCode()
        } else {
            flushProse()
        }

        if !extractedFootnotes.definitions.isEmpty {
            append(.footnotes(extractedFootnotes.definitions.map { definition in
                MarkdownFootnoteDefinition(
                    number: definition.number,
                    label: definition.label,
                    text: displayText(definition.text)
                )
            }))
        }

        return blocks
    }

    private static func parseCost(text: String, blocks: [MarkdownBlock]) -> Int {
        max(1, text.utf16.count * 2 + blocks.count * 96)
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" {
                level += 1
            } else {
                break
            }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = String(line.dropFirst(level))
        guard rest.hasPrefix(" ") else { return nil }
        let title = rest.trimmed
        return title.isEmpty ? nil : (level, title)
    }

    private struct ExtractedFootnote {
        var number: Int
        var label: String
        var text: String
    }

    private struct RawFootnoteDefinition {
        var label: String
        var text: String
    }

    private static func extractFootnotes(from lines: [String]) -> (
        lines: [String],
        definitions: [ExtractedFootnote],
        referenceNumbers: [String: Int]
    ) {
        var contentLines: [String] = []
        var rawDefinitions: [RawFootnoteDefinition] = []
        var seenDefinitionLabels: Set<String> = []
        var cursor = 0
        var inFence = false

        while cursor < lines.count {
            let line = lines[cursor]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                contentLines.append(line)
                cursor += 1
                continue
            }

            if !inFence, let start = footnoteDefinitionStart(line) {
                let normalized = normalizedFootnoteLabel(start.label)
                var body: [String] = []
                if !start.text.trimmed.isEmpty {
                    body.append(start.text.trimmed)
                }
                cursor += 1

                while cursor < lines.count {
                    let continuation = lines[cursor]
                    if continuation.trimmed.isEmpty {
                        if nextNonEmptyLineIsFootnoteContinuation(lines: lines, after: cursor) {
                            body.append("")
                            cursor += 1
                            continue
                        }
                        break
                    }
                    guard leadingIndent(continuation) >= 2 else { break }
                    body.append(continuation.trimmingCharacters(in: .whitespaces))
                    cursor += 1
                }

                guard !seenDefinitionLabels.contains(normalized) else { continue }
                seenDefinitionLabels.insert(normalized)
                rawDefinitions.append(RawFootnoteDefinition(
                    label: start.label,
                    text: body.joined(separator: "\n").trimmed
                ))
                continue
            }

            contentLines.append(line)
            cursor += 1
        }

        let knownLabels = Set(rawDefinitions.map { normalizedFootnoteLabel($0.label) })
        let referenceOrder = orderedFootnoteLabels(in: contentLines, knownLabels: knownLabels)
        var referenceNumbers: [String: Int] = [:]
        var nextNumber = 1

        for label in referenceOrder where referenceNumbers[label] == nil {
            referenceNumbers[label] = nextNumber
            nextNumber += 1
        }

        for definition in rawDefinitions {
            let normalized = normalizedFootnoteLabel(definition.label)
            guard referenceNumbers[normalized] == nil else { continue }
            referenceNumbers[normalized] = nextNumber
            nextNumber += 1
        }

        let definitions = rawDefinitions
            .compactMap { definition -> ExtractedFootnote? in
                let normalized = normalizedFootnoteLabel(definition.label)
                guard let number = referenceNumbers[normalized] else { return nil }
                return ExtractedFootnote(number: number, label: definition.label, text: definition.text)
            }
            .sorted { $0.number < $1.number }

        return (contentLines, definitions, referenceNumbers)
    }

    private static func footnoteDefinitionStart(_ line: String) -> (label: String, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[^"),
              let close = trimmed.range(of: "]:")
        else { return nil }
        let labelStart = trimmed.index(trimmed.startIndex, offsetBy: 2)
        let rawLabel = String(trimmed[labelStart..<close.lowerBound]).trimmed
        guard !rawLabel.isEmpty else { return nil }
        let text = String(trimmed[close.upperBound...]).trimmed
        return (rawLabel, text)
    }

    private static func nextNonEmptyLineIsFootnoteContinuation(lines: [String], after index: Int) -> Bool {
        var cursor = index + 1
        while cursor < lines.count {
            let line = lines[cursor]
            if line.trimmed.isEmpty {
                cursor += 1
                continue
            }
            return leadingIndent(line) >= 2
        }
        return false
    }

    private static func normalizedFootnoteLabel(_ label: String) -> String {
        label
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func orderedFootnoteLabels(in lines: [String], knownLabels: Set<String>) -> [String] {
        guard !knownLabels.isEmpty else { return [] }
        var labels: [String] = []
        var inFence = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            guard !inFence else { continue }
            for label in footnoteReferenceLabels(in: line) where knownLabels.contains(label) {
                labels.append(label)
            }
        }

        return labels
    }

    private static func footnoteReferenceLabels(in value: String) -> [String] {
        guard value.contains("[^") else { return [] }
        var labels: [String] = []
        var cursor = value.startIndex
        var inInlineCode = false

        while cursor < value.endIndex {
            let character = value[cursor]
            if character == "\\" {
                cursor = value.index(after: cursor)
                if cursor < value.endIndex {
                    cursor = value.index(after: cursor)
                }
                continue
            }
            if character == "`" {
                inInlineCode.toggle()
                cursor = value.index(after: cursor)
                continue
            }
            if !inInlineCode,
               value[cursor...].hasPrefix("[^"),
               let close = value[cursor...].firstIndex(of: "]") {
                let labelStart = value.index(cursor, offsetBy: 2)
                let label = String(value[labelStart..<close])
                labels.append(normalizedFootnoteLabel(label))
                cursor = value.index(after: close)
                continue
            }
            cursor = value.index(after: cursor)
        }

        return labels
    }

    private static func replaceFootnoteReferences(in block: MarkdownListBlock, references: [String: Int]) -> MarkdownListBlock {
        MarkdownListBlock(
            orderedStart: block.orderedStart,
            items: block.items.map { item in
                MarkdownListItem(
                    text: replaceFootnoteReferences(in: item.text, references: references),
                    taskState: item.taskState,
                    children: item.children.map { replaceFootnoteReferences(in: $0, references: references) }
                )
            }
        )
    }

    private static func replaceFootnoteReferences(in value: String, references: [String: Int]) -> String {
        guard !references.isEmpty, value.contains("[^") else { return value }
        var output = ""
        var cursor = value.startIndex
        var inInlineCode = false

        while cursor < value.endIndex {
            let character = value[cursor]
            if character == "\\" {
                output.append(character)
                cursor = value.index(after: cursor)
                if cursor < value.endIndex {
                    output.append(value[cursor])
                    cursor = value.index(after: cursor)
                }
                continue
            }
            if character == "`" {
                inInlineCode.toggle()
                output.append(character)
                cursor = value.index(after: cursor)
                continue
            }
            if !inInlineCode,
               value[cursor...].hasPrefix("[^"),
               let close = value[cursor...].firstIndex(of: "]") {
                let labelStart = value.index(cursor, offsetBy: 2)
                let label = String(value[labelStart..<close])
                if let number = references[normalizedFootnoteLabel(label)] {
                    output += "[\(number)]"
                    cursor = value.index(after: close)
                    continue
                }
            }
            output.append(character)
            cursor = value.index(after: cursor)
        }

        return output
    }

    private static func parseImage(_ line: String) -> (alt: String, source: String, title: String?)? {
        guard line.hasPrefix("!["),
              let closeAlt = line.firstIndex(of: "]")
        else { return nil }

        let openDestination = line.index(after: closeAlt)
        guard openDestination < line.endIndex,
              line[openDestination] == "(",
              line.last == ")"
        else { return nil }

        let altStart = line.index(line.startIndex, offsetBy: 2)
        let alt = String(line[altStart..<closeAlt]).trimmed
        let destinationStart = line.index(after: openDestination)
        let destinationEnd = line.index(before: line.endIndex)
        let destination = String(line[destinationStart..<destinationEnd]).trimmed
        guard !destination.isEmpty else { return nil }

        let parsed = parseImageDestination(destination)
        guard !parsed.source.isEmpty else { return nil }
        return (alt, parsed.source, parsed.title)
    }

    private static func parseImageDestination(_ value: String) -> (source: String, title: String?) {
        var remaining = value.trimmed
        var source = ""

        if remaining.hasPrefix("<"), let close = remaining.firstIndex(of: ">") {
            source = String(remaining[remaining.index(after: remaining.startIndex)..<close]).trimmed
            remaining = String(remaining[remaining.index(after: close)...]).trimmed
        } else if let split = remaining.firstIndex(where: { $0.isWhitespace }) {
            source = String(remaining[..<split]).trimmed
            remaining = String(remaining[split...]).trimmed
        } else {
            source = remaining
            remaining = ""
        }

        let title = unquotedMarkdownTitle(remaining)
        return (source, title)
    }

    private static func unquotedMarkdownTitle(_ value: String) -> String? {
        let trimmed = value.trimmed
        guard trimmed.count >= 2 else { return nil }
        guard let first = trimmed.first, let last = trimmed.last else { return nil }
        guard (first == "\"" && last == "\"") || (first == "'" && last == "'") else {
            return trimmed.isEmpty ? nil : trimmed
        }
        let unquoted = String(trimmed.dropFirst().dropLast()).trimmed
        return unquoted.isEmpty ? nil : unquoted
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        guard let first = compact.first, ["-", "_", "*"].contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseQuote(lines: [String], index: Int) -> (text: String, nextIndex: Int)? {
        guard isQuoteLine(lines[index]) else { return nil }
        var out: [String] = []
        var cursor = index
        while cursor < lines.count, isQuoteLine(lines[cursor]) {
            var line = lines[cursor].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(">") {
                line.removeFirst()
                if line.hasPrefix(" ") { line.removeFirst() }
            }
            out.append(line)
            cursor += 1
        }
        return (out.joined(separator: "\n").trimmed, cursor)
    }

    private static func isQuoteLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
    }

    private static func parseList(lines: [String], index: Int) -> (block: MarkdownListBlock, nextIndex: Int)? {
        guard let first = listItem(lines[index]) else { return nil }
        let parsed = parseListLevel(
            lines: lines,
            index: index,
            baseIndent: first.indent,
            ordered: first.number != nil
        )
        return parsed.block.items.isEmpty ? nil : parsed
    }

    private static func parseListLevel(
        lines: [String],
        index: Int,
        baseIndent: Int,
        ordered: Bool
    ) -> (block: MarkdownListBlock, nextIndex: Int) {
        var cursor = index
        var items: [MarkdownListItem] = []
        var orderedStart: Int?

        while cursor < lines.count {
            let line = lines[cursor]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }

            if let item = listItem(line) {
                if item.indent < baseIndent {
                    break
                }

                if item.indent > baseIndent {
                    guard !items.isEmpty else { break }
                    let nested = parseListLevel(
                        lines: lines,
                        index: cursor,
                        baseIndent: item.indent,
                        ordered: item.number != nil
                    )
                    items[items.count - 1].children.append(nested.block)
                    cursor = nested.nextIndex
                    continue
                }

                guard (item.number != nil) == ordered else { break }
                if orderedStart == nil {
                    orderedStart = item.number
                }
                items.append(markdownListItem(from: item.text, taskListsAllowed: item.number == nil))
                cursor += 1
                continue
            }

            if leadingIndent(line) > baseIndent, !items.isEmpty {
                items[items.count - 1].text += "\n" + trimmed
                cursor += 1
                continue
            }

            break
        }

        return (
            MarkdownListBlock(orderedStart: ordered ? orderedStart ?? 1 : nil, items: items),
            cursor
        )
    }

    private static func markdownListItem(from text: String, taskListsAllowed: Bool) -> MarkdownListItem {
        guard taskListsAllowed else { return MarkdownListItem(text: text, taskState: nil) }
        let trimmed = text.trimmed
        for marker in ["[ ] ", "[x] ", "[X] "] where trimmed.hasPrefix(marker) {
            return MarkdownListItem(
                text: String(trimmed.dropFirst(marker.count)).trimmed,
                taskState: marker != "[ ] "
            )
        }
        return MarkdownListItem(text: text, taskState: nil)
    }

    private static func parseMathBlock(lines: [String], index: Int) -> (text: String, nextIndex: Int)? {
        parseDelimitedBlock(lines: lines, index: index, opening: "$$", closing: "$$") ??
            parseDelimitedBlock(lines: lines, index: index, opening: "\\[", closing: "\\]")
    }

    private static func parseDelimitedBlock(
        lines: [String],
        index: Int,
        opening: String,
        closing: String
    ) -> (text: String, nextIndex: Int)? {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(opening) else { return nil }

        let afterOpening = String(trimmed.dropFirst(opening.count))
        if let closeRange = afterOpening.range(of: closing) {
            let expression = String(afterOpening[..<closeRange.lowerBound]).trimmed
            return expression.isEmpty ? nil : (expression, index + 1)
        }

        var out: [String] = []
        if !afterOpening.trimmed.isEmpty {
            out.append(afterOpening)
        }

        var cursor = index + 1
        while cursor < lines.count {
            let current = lines[cursor]
            if let closeRange = current.range(of: closing) {
                let beforeClose = String(current[..<closeRange.lowerBound])
                if !beforeClose.trimmed.isEmpty {
                    out.append(beforeClose)
                }
                let expression = out.joined(separator: "\n").trimmed
                return expression.isEmpty ? nil : (expression, cursor + 1)
            }
            out.append(current)
            cursor += 1
        }

        let expression = out.joined(separator: "\n").trimmed
        return expression.isEmpty ? nil : (expression, cursor)
    }

    private static func listItem(_ line: String) -> (indent: Int, number: Int?, text: String)? {
        let indent = leadingIndent(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
            return (indent, nil, String(trimmed.dropFirst(marker.count)).trimmed)
        }

        let characters = Array(trimmed)
        var cursor = 0
        while cursor < characters.count, characters[cursor].isNumber {
            cursor += 1
        }
        guard cursor > 0,
              cursor + 1 < characters.count,
              characters[cursor] == "." || characters[cursor] == ")",
              characters[cursor + 1].isWhitespace,
              let number = Int(String(characters[..<cursor]))
        else { return nil }
        return (indent, number, String(characters.dropFirst(cursor + 2)).trimmed)
    }

    private static func leadingIndent(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " {
                count += 1
            } else if character == "\t" {
                count += 4
            } else {
                break
            }
        }
        return count
    }

    private static func parseTable(
        lines: [String],
        index: Int
    ) -> (header: [String], alignments: [MarkdownTableAlignment], rows: [[String]], nextIndex: Int)? {
        guard index + 1 < lines.count,
              lines[index].contains("|"),
              let alignments = tableDividerAlignments(lines[index + 1])
        else { return nil }

        let header = tableCells(lines[index])
        guard !header.isEmpty else { return nil }
        var rows: [[String]] = []
        var cursor = index + 2
        while cursor < lines.count {
            let line = lines[cursor]
            guard line.contains("|"), !line.trimmed.isEmpty else { break }
            let cells = tableCells(line)
            guard !cells.isEmpty else { break }
            rows.append(cells)
            cursor += 1
        }
        return (header, alignments, rows, cursor)
    }

    private static func tableDividerAlignments(_ line: String) -> [MarkdownTableAlignment]? {
        let cells = tableCells(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [MarkdownTableAlignment] = []
        for cell in cells {
            var value = cell
            let alignsLeading = value.hasPrefix(":")
            let alignsTrailing = value.hasSuffix(":")
            if alignsLeading { value.removeFirst() }
            if alignsTrailing { value.removeLast() }
            guard value.count >= 3, value.allSatisfy({ $0 == "-" }) else { return nil }
            if alignsLeading && alignsTrailing {
                alignments.append(.center)
            } else if alignsTrailing {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func tableCells(_ line: String) -> [String] {
        var value = line.trimmed
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.split(separator: "|", omittingEmptySubsequences: false).map { String($0).trimmed }
    }
}

private struct MarkdownProseText: View {
    @Environment(SkillCatalogStore.self) private var skillCatalog
    @Environment(\.colorScheme) private var colorScheme

    var text: String
    var fontSize: CGFloat
    var weight: Font.Weight = .regular
    var foreground: Color = JazTheme.ink
    var frameAlignment: Alignment = .leading
    var textAlignment: TextAlignment = .leading
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void
    @State private var latexReady = false
    @State private var latexError: String?

    var body: some View {
        let source = linkedSource
        if latexError == nil, Self.containsInlineLatex(source) {
            stableLatexOverlay(source)
                .onChange(of: source) { _, _ in
                    latexReady = false
                    latexError = nil
                }
        } else {
            nativeText
        }
    }

    private var attributed: AttributedString {
        var value = MarkdownProseAttributedCache.value(
            text: text,
            styleSignature: styleSignature,
            skillSignature: skillSignature
        ) {
            baseAttributed
        }
        TextFindHighlighter.apply(to: &value, highlight: findHighlight)
        return value
    }

    private var baseAttributed: AttributedString {
        let segments = MentionCodec.decode(linkedSource)
        var value = AttributedString()

        for segment in segments {
            if segment.mention != nil {
                value += MentionTextStyle.attributedToken(segment.text, fontSize: fontSize)
            } else {
                for inline in InlineMathSegmenter.parse(segment.text) {
                    value += inline.isMath
                        ? inlineMathAttributedString(inline.text)
                        : proseAttributedString(inline.text)
                }
            }
        }

        return value
    }

    private var styleSignature: String {
        "\(fontSize)|\(String(describing: weight))|\(String(describing: foreground))"
    }

    private var skillSignature: String {
        guard text.contains("$") else { return "" }
        return skillCatalog.markdownSkillSignature
    }

    private func inlineMathAttributedString(_ expression: String) -> AttributedString {
        var attributed = AttributedString(expression)
        attributed.font = JazFont.mono(fontSize - 1, weight: .medium)
        attributed.foregroundColor = JazTheme.primaryStrong
        return attributed
    }

    private func proseAttributedString(_ source: String) -> AttributedString {
        MarkdownInlineStyle.attributedString(source, fontSize: fontSize, weight: weight, foreground: foreground)
    }

    private var linkedSource: String {
        FileReferenceParser.markdownLinkifyFileReferences(
            in: linkifyKnownSkills(text, sortedSkills: skillCatalog.markdownLinkSkills)
        )
    }

    private var nativeText: some View {
        Text(attributed)
            .lineSpacing(4)
            .multilineTextAlignment(textAlignment)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: frameAlignment)
            .environment(\.openURL, OpenURLAction { url in
                if openURL(url) {
                    return .handled
                }
                return .systemAction
            })
    }

    private func stableLatexOverlay(_ source: String) -> some View {
        nativeText
            // The native text owns layout from the first render. MathJax only
            // paints over it once ready, so script load does not move the thread.
            .opacity(latexReady ? 0 : 1)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    MarkdownLatexWebView(
                        document: MarkdownLatexDocument.markdownProse(
                            source: source,
                            fontSize: fontSize,
                            fontWeight: cssFontWeight,
                            textAlignment: textAlignment,
                            colorScheme: colorScheme
                        ),
                        scrollEnabled: false,
                        onOpenURL: openURLFromWebView,
                        onHeightChange: { _ in
                            latexReady = true
                        },
                        onError: { error in
                            latexError = error
                        }
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .opacity(latexReady ? 1 : 0)
                }
                .allowsHitTesting(latexReady)
            }
    }

    private var cssFontWeight: Int {
        switch weight {
        case .black, .heavy, .bold:
            return 700
        case .semibold:
            return 600
        case .medium:
            return 500
        default:
            return 400
        }
    }

    private func openURLFromWebView(_ url: URL) {
        _ = openURL(url)
    }

    private func openURL(_ url: URL) -> Bool {
        if let reference = FileReferenceParser.reference(from: url) {
            onOpenFileReference(reference)
            return true
        }
        if JazDeepLink.parse(url) != nil {
            onOpenWebURL(url)
            return true
        }
        if Self.isPreviewableWebURL(url) {
            onOpenWebURL(url)
            return true
        }
        return false
    }

    private static func containsInlineLatex(_ source: String) -> Bool {
        source.contains("\\(") && source.contains("\\)")
    }

    private func linkifyKnownSkills(_ source: String, sortedSkills: [SkillInfo]) -> String {
        guard source.contains("$"), !sortedSkills.isEmpty else { return source }
        let characters = Array(source)
        var output = ""
        var index = 0
        var inInlineCode = false

        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                inInlineCode.toggle()
                output.append(character)
                index += 1
                continue
            }

            if character == "$", !inInlineCode, canStartSkillToken(characters, at: index) {
                if let skill = sortedSkills.first(where: { matchesSkill($0, characters: characters, at: index) }) {
                    output += MentionCodec.encode(sigil: "$", name: skill.name, target: skill.path)
                    index += skill.name.count + 1
                    continue
                }
            }

            output.append(character)
            index += 1
        }

        return output
    }

    private func canStartSkillToken(_ characters: [Character], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = characters[index - 1]
        return !(previous.isLetter || previous.isNumber || previous == "_" || previous == "[" || previous == "\\" || previous == "-")
    }

    private func matchesSkill(_ skill: SkillInfo, characters: [Character], at index: Int) -> Bool {
        let token = Array("$\(skill.name)")
        guard index + token.count <= characters.count else { return false }
        guard Array(characters[index..<(index + token.count)]) == token else { return false }
        let after = index + token.count
        guard after < characters.count else { return true }
        let next = characters[after]
        return !(next.isLetter || next.isNumber || next == "_" || next == "-")
    }

    private static func isPreviewableWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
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

private struct MarkdownHeading: View {
    var level: Int
    var text: String
    var baseFontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        MarkdownProseText(
            text: text,
            fontSize: size,
            weight: .semibold,
            foreground: JazTheme.ink,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .padding(.top, level <= 2 ? 4 : 1)
    }

    private var size: CGFloat {
        switch level {
        case 1: baseFontSize + 6
        case 2: baseFontSize + 4
        case 3: baseFontSize + 2
        default: baseFontSize + 1
        }
    }
}

private struct MarkdownList: View {
    var items: [MarkdownListItem]
    var orderedStart: Int?
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { offset in
                let item = items[offset]
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        markerView(for: item, offset: offset)
                        MarkdownProseText(
                            text: item.text,
                            fontSize: fontSize,
                            findHighlight: findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                    }

                    ForEach(item.children.indices, id: \.self) { childIndex in
                        let child = item.children[childIndex]
                        MarkdownList(
                            items: child.items,
                            orderedStart: child.orderedStart,
                            fontSize: fontSize,
                            findHighlight: findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                        .padding(.leading, markerWidth + 8)
                    }
                }
            }
        }
    }

    private var markerWidth: CGFloat {
        orderedStart == nil ? 14 : 30
    }

    @ViewBuilder
    private func markerView(for item: MarkdownListItem, offset: Int) -> some View {
        if let checked = item.taskState, orderedStart == nil {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.jazSystem(fontSize - 1, weight: .semibold))
                .foregroundStyle(checked ? JazTheme.ok : JazTheme.ink3)
                .frame(width: markerWidth, alignment: .trailing)
                .padding(.top, 2)
                .accessibilityLabel(checked ? "Completed task" : "Pending task")
        } else {
            Text(marker(for: offset))
                .font(orderedStart == nil ? JazFont.ui(fontSize, weight: .semibold) : JazFont.mono(fontSize - 1))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: markerWidth, alignment: .trailing)
                .padding(.top, 1)
                .textSelection(.disabled)
        }
    }

    private func marker(for offset: Int) -> String {
        orderedStart.map { "\($0 + offset)." } ?? "•"
    }
}

private struct MarkdownQuote: View {
    var text: String
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        MarkdownProseText(
            text: text,
            fontSize: fontSize,
            foreground: JazTheme.ink2,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
    }
}

private struct MarkdownRule: View {
    var body: some View {
        Rectangle()
            .fill(JazTheme.border)
            .frame(height: 0.5)
            .padding(.vertical, 4)
    }
}

private struct MarkdownFootnoteList: View {
    var definitions: [MarkdownFootnoteDefinition]
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(definitions) { definition in
                HStack(alignment: .top, spacing: 8) {
                    Text("[\(definition.number)]")
                        .font(JazFont.mono(max(10, fontSize - 2), weight: .semibold))
                        .foregroundStyle(JazTheme.primaryStrong)
                        .frame(width: 34, alignment: .trailing)
                        .padding(.top, 1)
                        .textSelection(.enabled)
                    MarkdownProseText(
                        text: definition.text.isEmpty ? definition.label : definition.text,
                        fontSize: max(11, fontSize - 1),
                        foreground: JazTheme.ink2,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }
}

private struct MarkdownImageBlock: View {
    var alt: String
    var source: String
    var title: String?
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var url: URL? {
        URL(string: source)
    }

    private var previewURL: URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    private var fileReference: FileReference? {
        let trimmed = source.trimmed
        guard previewURL == nil, !trimmed.isEmpty else { return nil }
        guard trimmed.hasPrefix("/") ||
            trimmed.lowercased().hasPrefix("file://") ||
            (!trimmed.contains("://") && trimmed.contains("/"))
        else { return nil }
        return FileReferenceParser.parseLoose(trimmed)
    }

    private var caption: String? {
        if let title, !title.isEmpty { return title }
        if !alt.isEmpty { return alt }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let previewURL {
                Button {
                    onOpenWebURL(previewURL)
                } label: {
                    AsyncImage(
                        url: previewURL,
                        transaction: Transaction(animation: .easeOut(duration: 0.18))
                    ) { phase in
                        imagePhaseView(phase)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
            } else {
                fallbackRow
            }

            if let caption {
                MarkdownProseText(
                    text: caption,
                    fontSize: fontSize - 1,
                    foreground: JazTheme.ink3,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func imagePhaseView(_ phase: AsyncImagePhase) -> some View {
        switch phase {
        case let .success(image):
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                .overlay(imageOutline)
        case .failure:
            fallbackRow
        case .empty:
            imagePlaceholder
        @unknown default:
            imagePlaceholder
        }
    }

    private var imagePlaceholder: some View {
        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
            .fill(JazTheme.surface)
            .frame(maxWidth: .infinity, minHeight: 154, maxHeight: 154)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.jazSystem(20, weight: .medium))
                    Text("Loading image")
                        .font(JazFont.ui(12, weight: .medium))
                }
                .foregroundStyle(JazTheme.ink3)
            }
            .overlay(imageOutline)
    }

    @ViewBuilder
    private var fallbackRow: some View {
        if let fileReference {
            Button {
                onOpenFileReference(fileReference)
            } label: {
                fallbackContent(title: "Open image reference", detail: fileReference.display, icon: "doc.text.magnifyingglass")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Open \(fileReference.display)")
        } else if let previewURL {
            Button {
                onOpenWebURL(previewURL)
            } label: {
                fallbackContent(title: "Open image", detail: previewURL.absoluteString, icon: "photo")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(accessibilityLabel)
        } else {
            fallbackContent(title: "Image unavailable", detail: source, icon: "photo")
        }
    }

    private func fallbackContent(title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.jazSystem(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    private var imageOutline: some View {
        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
            .strokeBorder(markdownImageOutlineColor, lineWidth: 1)
    }

    private var accessibilityLabel: String {
        if let caption {
            return "Open image, \(caption)"
        }
        return "Open image"
    }
}

private let markdownImageOutlineColor = Color(uiColor: UIColor { trait in
    trait.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.1)
        : UIColor.black.withAlphaComponent(0.1)
})

private struct MarkdownMathBlock: View {
    @Environment(\.colorScheme) private var colorScheme

    var expression: String
    var findHighlight: TextFindHighlight?
    @State private var latexReady = false
    @State private var latexError: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.horizontal) {
                Text(renderedExpression)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(latexReady ? 0 : 1)

            if latexError == nil {
                GeometryReader { proxy in
                    MarkdownLatexWebView(
                        document: MarkdownLatexDocument.displayMath(
                            expression: expression,
                            colorScheme: colorScheme
                        ),
                        scrollEnabled: true,
                        onHeightChange: { _ in
                            latexReady = true
                        },
                        onError: { error in
                            latexError = error
                        }
                    )
                    .frame(width: proxy.size.width, height: displayHeight)
                    .opacity(latexReady ? 1 : 0)
                }
                .allowsHitTesting(latexReady)
            }
        }
        .frame(height: displayHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: expression) { _, _ in
            latexReady = false
            latexError = nil
        }
    }

    private var displayHeight: CGFloat {
        let lineCount = max(1, expression.components(separatedBy: .newlines).count)
        return min(180, max(44, CGFloat(lineCount) * 24 + 20))
    }

    private var renderedExpression: AttributedString {
        var attributed = AttributedString(expression.isEmpty ? " " : expression)
        attributed.font = JazFont.mono(13, weight: .medium)
        attributed.foregroundColor = JazTheme.ink
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private let markdownTableColumnWidth: CGFloat = 132

private struct MarkdownTable: View {
    var header: [String]
    var alignments: [MarkdownTableAlignment]
    var rows: [[String]]
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                MarkdownTableRow(
                    cells: normalized(header),
                    alignments: normalizedAlignments,
                    header: true,
                    fontSize: fontSize,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                ForEach(rows.indices, id: \.self) { rowIndex in
                    let row = rows[rowIndex]
                    MarkdownTableRow(
                        cells: normalized(row),
                        alignments: normalizedAlignments,
                        header: false,
                        fontSize: fontSize,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .strokeBorder(JazTheme.border, lineWidth: 0.5)
            )
        }
    }

    private func normalized(_ cells: [String]) -> [String] {
        if cells.count >= columnCount { return Array(cells.prefix(columnCount)) }
        return cells + Array(repeating: "", count: columnCount - cells.count)
    }

    private var normalizedAlignments: [MarkdownTableAlignment] {
        if alignments.count >= columnCount { return Array(alignments.prefix(columnCount)) }
        return alignments + Array(repeating: .leading, count: columnCount - alignments.count)
    }
}

private struct MarkdownTableRow: View {
    var cells: [String]
    var alignments: [MarkdownTableAlignment]
    var header: Bool
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { offset in
                let cell = cells[offset]
                MarkdownTableCell(
                    text: cell,
                    alignment: alignment(for: offset),
                    header: header,
                    fontSize: fontSize,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
            }
        }
        .background(header ? JazTheme.surface : JazTheme.bg)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JazTheme.border)
                .frame(height: 0.5)
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                ForEach(1..<cells.count, id: \.self) { column in
                    Rectangle()
                        .fill(JazTheme.border)
                        .frame(width: 0.5, height: proxy.size.height)
                        .offset(x: CGFloat(column) * markdownTableColumnWidth - 0.25)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func alignment(for offset: Int) -> MarkdownTableAlignment {
        guard alignments.indices.contains(offset) else { return .leading }
        return alignments[offset]
    }
}

private struct MarkdownTableCell: View {
    var text: String
    var alignment: MarkdownTableAlignment
    var header: Bool
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        MarkdownProseText(
            text: text.isEmpty ? " " : text,
            fontSize: fontSize - 1,
            weight: header ? .semibold : .regular,
            foreground: header ? JazTheme.ink : JazTheme.ink2,
            frameAlignment: alignment.frameAlignment,
            textAlignment: alignment.textAlignment,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(width: markdownTableColumnWidth, alignment: alignment.frameAlignment)
    }
}

private struct MarkdownCodeBlock: View {
    var language: String?
    var code: String
    var findHighlight: TextFindHighlight?

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(renderedLanguageLabel)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    withAnimation(.easeOut(duration: 0.16)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation(.easeOut(duration: 0.16)) {
                            copied = false
                        }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(JazFont.ui(11, weight: .medium))
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(JazTheme.surface)

            Divider().overlay(JazTheme.border)

            ScrollView([.horizontal, .vertical]) {
                Text(renderedCode)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: markdownCodeBlockMaxHeight)
            .background(JazTheme.bg)
        }
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    private var languageLabel: String {
        let value = language?.trimmed ?? ""
        return value.isEmpty ? "code" : value
    }

    private var renderedLanguageLabel: AttributedString {
        var attributed = AttributedString(languageLabel)
        attributed.font = JazFont.mono(10, weight: .medium)
        attributed.foregroundColor = JazTheme.ink3
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }

    private var renderedCode: AttributedString {
        var attributed = CodeSyntaxHighlighter.attributedText(
            code.isEmpty ? " " : code,
            language: language,
            fontSize: 12
        )
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

struct SkeletonRows: View {
    var count: Int = 6

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(JazTheme.surface2.opacity(index.isMultiple(of: 2) ? 0.75 : 0.55))
                    .frame(height: index == 0 ? 44 : 34)
                    .redacted(reason: .placeholder)
            }
        }
    }
}

struct RuntimeBadge: View {
    var session: JazSession

    var body: some View {
        if session.isACP {
            Text(session.runtimeRef?.agent ?? "agent")
                .font(JazFont.mono(10, weight: .medium))
                .foregroundStyle(JazTheme.primaryStrong)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(JazTheme.primarySoft))
        }
    }
}

struct ACPStateModeBadge: View {
    var state: String?
    var modes: ACPModeState?

    private var normalizedState: String {
        SessionEventLogic.normalized(state)
    }

    private var currentModeID: String {
        modes?.currentModeID?.trimmed ?? ""
    }

    private var visible: Bool {
        !normalizedState.isEmpty || !currentModeID.isEmpty
    }

    private var stateLabel: String? {
        guard !normalizedState.isEmpty else { return nil }
        switch normalizedState {
        case "starting": return "starting"
        case "running": return "running"
        case "idle": return "idle"
        case "cancelled": return "cancelled"
        case "failed", "error": return "failed"
        default: return normalizedState.replacingOccurrences(of: "_", with: " ")
        }
    }

    private var modeLabel: String? {
        guard !currentModeID.isEmpty else { return nil }
        if let mode = modes?.availableModes?.first(where: { $0.id == currentModeID }),
           let name = mode.name?.trimmed,
           !name.isEmpty {
            return name
        }
        if currentModeID == modes?.planModeID?.trimmed {
            return "plan"
        }
        if currentModeID == modes?.executionModeID?.trimmed {
            return "execute"
        }
        return currentModeID.replacingOccurrences(of: "_", with: " ")
    }

    private var label: String {
        [stateLabel, modeLabel].compactMap { value in
            let trimmed = value?.trimmed ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch normalizedState {
        case "starting", "running":
            return JazTheme.running
        case "idle":
            return JazTheme.ok
        case "failed", "error":
            return JazTheme.danger
        case "cancelled":
            return JazTheme.ink3
        default:
            return currentModeID.isEmpty ? JazTheme.ink3 : JazTheme.primary
        }
    }

    var body: some View {
        if visible {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(label)
                    .lineLimit(1)
            }
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(JazTheme.ink2)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(JazTheme.bg))
            .overlay(
                Capsule()
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
            .accessibilityLabel("Agent state \(label)")
        }
    }
}

struct StatusDot: View {
    var status: String
    var error: String?
    var updatedAt: String?
    var lastActivityAt: String?

    var body: some View {
        switch status.trimmed.lowercased() {
        case "running":
            if runningVisible {
                Circle()
                    .fill(JazTheme.running)
                    .frame(width: 7, height: 7)
                    .symbolEffect(.pulse)
                    .accessibilityLabel("Running")
            }
        case "error", "failed":
            Circle()
                .fill(JazTheme.danger)
                .frame(width: 7, height: 7)
                .accessibilityLabel(error ?? "Error")
        default:
            EmptyView()
        }
    }

    private var runningVisible: Bool {
        guard updatedAt != nil || lastActivityAt != nil else { return true }
        let signal = SessionLiveness.signal(
            running: true,
            updatedAt: updatedAt ?? "",
            lastActivityAt: lastActivityAt
        )
        return signal.countsAsCurrentWork
    }
}
