import SwiftUI

nonisolated struct MarkdownFootnoteDefinition: Identifiable, Hashable, Sendable {
    var number: Int
    var label: String
    var text: String

    var id: String { "\(number):\(label)" }
}

nonisolated struct MarkdownListItem: Hashable, Sendable {
    var text: String
    var taskState: Bool?
    var children: [MarkdownListBlock] = []
}

nonisolated struct MarkdownListBlock: Hashable, Sendable {
    var orderedStart: Int?
    var items: [MarkdownListItem]
}

nonisolated enum MarkdownTableAlignment: Hashable, Sendable {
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

nonisolated struct MarkdownBlock: Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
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

enum MarkdownProseAttributedCache {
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
            cost: max(1, text.utf16.count * 4 + value.runs.count * 160)
        )
        return value
    }
}

nonisolated struct MarkdownCodeFence: Hashable, Sendable {
    let marker: Character
    let length: Int
    let indent: Int
    let infoString: String?

    private static let lineEdgeWhitespace = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r"))

    /// Parses a CommonMark fenced code block opener (` ``` ` or `~~~`, 3+ repeated markers).
    /// Backtick fences reject backticks inside the info string so inline code spans never open a fence.
    static func opening(from line: String) -> MarkdownCodeFence? {
        let content = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        let indent = content.prefix { $0 == " " }.count
        let trimmed = content.trimmingCharacters(in: lineEdgeWhitespace)
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let length = trimmed.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        let info = trimmed.dropFirst(length).trimmingCharacters(in: lineEdgeWhitespace)
        if marker == "`", info.contains("`") {
            return nil
        }
        return MarkdownCodeFence(
            marker: marker,
            length: length,
            indent: indent,
            infoString: info.isEmpty ? nil : info
        )
    }

    /// Closes only on a line with at least `length` matching markers and optional whitespace.
    func isClosed(by line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: Self.lineEdgeWhitespace)
        guard trimmed.first == marker else { return false }
        let run = trimmed.prefix { $0 == marker }.count
        guard run >= length else { return false }
        return trimmed.dropFirst(run).trimmingCharacters(in: Self.lineEdgeWhitespace).isEmpty
    }

    /// Strips up to the opening fence's leading space indentation from a body line (CommonMark §4.5).
    func stripBodyIndent(from line: String) -> String {
        guard indent > 0 else { return line }
        var removed = 0
        var cursor = line.startIndex
        while removed < indent, cursor < line.endIndex, line[cursor] == " " {
            cursor = line.index(after: cursor)
            removed += 1
        }
        return removed > 0 ? String(line[cursor...]) : line
    }
}

/// Shared line-by-line state machine for CommonMark fenced code blocks.
nonisolated struct MarkdownFenceTracker: Hashable, Sendable {
    enum Transition: Equatable {
        case opened(MarkdownCodeFence)
        case closed(MarkdownCodeFence)
        case inside(MarkdownCodeFence)
        case outside
    }

    private(set) var openFence: MarkdownCodeFence?

    mutating func advance(line: String) -> Transition {
        if let fence = openFence {
            if fence.isClosed(by: line) {
                openFence = nil
                return .closed(fence)
            }
            return .inside(fence)
        }
        if let fence = MarkdownCodeFence.opening(from: line) {
            openFence = fence
            return .opened(fence)
        }
        return .outside
    }
}

nonisolated enum MarkdownBlockParser {
    @MainActor private static let cache: NSCache<MarkdownBlockCacheKey, MarkdownBlockCacheEntry> = {
        let cache = NSCache<MarkdownBlockCacheKey, MarkdownBlockCacheEntry>()
        cache.countLimit = 700
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    @MainActor static func cachedParse(_ text: String) -> [MarkdownBlock] {
        let key = MarkdownBlockCacheKey(text: text)
        if let cached = cache.object(forKey: key) {
            return cached.blocks
        }
        let blocks = parse(text)
        guard !Task.isCancelled else { return blocks }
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
        var fences = MarkdownFenceTracker()
        let rawLines = splitLines(text)
        // Footnotes always involve a `[^` marker. When the document has none —
        // the common case for chat prose — extractFootnotes is a no-op that just
        // copies every line back, so skip its full-document scan entirely.
        let extractedFootnotes: (lines: [String], definitions: [ExtractedFootnote], referenceNumbers: [String: Int])
        if text.contains("[^") {
            extractedFootnotes = extractFootnotes(from: rawLines)
        } else {
            extractedFootnotes = (lines: rawLines, definitions: [], referenceNumbers: [:])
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
            proseLines.removeAll()
            guard !value.isEmpty else { return }
            guard value.contains("![") else {
                append(.prose(displayText(value)))
                return
            }
            func prose(_ text: Substring) {
                let trimmed = String(text).trimmed
                if !trimmed.isEmpty { append(.prose(displayText(trimmed))) }
            }
            var start = value.startIndex
            for range in imageRanges(in: value) {
                guard let image = parseImage(String(value[range])) else { continue }
                prose(value[start..<range.lowerBound])
                append(.image(alt: displayText(image.alt), source: image.source, title: image.title.map(displayText)))
                start = range.upperBound
            }
            prose(value[start...])
        }

        func flushCode(language: String?) {
            let value = codeLines.joined(separator: "\n")
            append(.code(language: language, value))
            codeLines.removeAll()
        }

        while index < lines.count {
            guard !Task.isCancelled else { return [] }
            let line = lines[index]
            switch fences.advance(line: line) {
            case .opened:
                flushProse()
                index += 1
                continue
            case let .inside(fence):
                codeLines.append(fence.stripBodyIndent(from: line))
                index += 1
                continue
            case let .closed(fence):
                flushCode(language: fence.infoString)
                index += 1
                continue
            case .outside:
                break
            }
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)

            if trimmedLine.isEmpty {
                flushProse()
                index += 1
                continue
            }

            if let math = MarkdownMathParser.parseBlock(lines: lines, index: index) {
                flushProse()
                append(.math(math.expression))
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

        if let openFence = fences.openFence {
            flushCode(language: openFence.infoString)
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

    private static func splitLines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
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
        var fences = MarkdownFenceTracker()

        while cursor < lines.count, !Task.isCancelled {
            let line = lines[cursor]
            if case .outside = fences.advance(line: line), let start = footnoteDefinitionStart(line) {
                let normalized = normalizedFootnoteLabel(start.label)
                var body: [String] = []
                if !start.text.trimmed.isEmpty {
                    body.append(start.text.trimmed)
                }
                cursor += 1

                while cursor < lines.count, !Task.isCancelled {
                    let continuation = lines[cursor]
                    if continuation.trimmed.isEmpty {
                        var next = cursor + 1
                        while next < lines.count, lines[next].allSatisfy(\.isWhitespace) {
                            next += 1
                        }
                        guard next < lines.count, leadingIndent(lines[next]) >= 2 else { break }
                        body.append(contentsOf: repeatElement("", count: next - cursor))
                        cursor = next
                        continue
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

        guard !Task.isCancelled else { return ([], [], [:]) }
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

    private static func normalizedFootnoteLabel(_ label: String) -> String {
        label
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func orderedFootnoteLabels(in lines: [String], knownLabels: Set<String>) -> [String] {
        guard !knownLabels.isEmpty else { return [] }
        var labels: [String] = []
        var fences = MarkdownFenceTracker()

        for line in lines {
            guard !Task.isCancelled else { return [] }
            guard case .outside = fences.advance(line: line) else { continue }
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

    /// Leave escaped examples, inline code and ordinary link destinations alone.
    private static func imageRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var cursor = text.startIndex
        var codeTicks = 0
        while cursor < text.endIndex, !Task.isCancelled {
            let character = text[cursor]
            if character == "`" {
                let ticks = text[cursor...].prefix { $0 == "`" }.count
                if codeTicks == 0 { codeTicks = ticks }
                else if ticks == codeTicks { codeTicks = 0 }
                cursor = text.index(cursor, offsetBy: ticks)
            } else if codeTicks == 0 && character == "\\" {
                cursor = text.index(cursor, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            } else if codeTicks == 0, let end = FileReferenceParser.markdownLinkEnd(in: text, at: cursor) {
                if character == "!" { ranges.append(cursor..<end) }
                cursor = end
            } else {
                cursor = text.index(after: cursor)
            }
        }
        return ranges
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
        if !remaining.isEmpty && title == nil && !value.hasPrefix("<") { return (value, nil) }
        return (source, title)
    }

    private static func unquotedMarkdownTitle(_ value: String) -> String? {
        let trimmed = value.trimmed
        guard trimmed.count >= 2 else { return nil }
        guard let first = trimmed.first, let last = trimmed.last else { return nil }
        guard (first == "\"" && last == "\"") || (first == "'" && last == "'") else {
            return nil
        }
        let unquoted = String(trimmed.dropFirst().dropLast()).trimmed
        return unquoted.isEmpty ? nil : unquoted
    }

    private static func isRule(_ line: String) -> Bool {
        guard let marker = line.first, marker == "-" || marker == "_" || marker == "*" else { return false }
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        guard let first = compact.first, ["-", "_", "*"].contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseQuote(lines: [String], index: Int) -> (text: String, nextIndex: Int)? {
        guard isQuoteLine(lines[index]) else { return nil }
        var out: [String] = []
        var cursor = index
        while cursor < lines.count, !Task.isCancelled, isQuoteLine(lines[cursor]) {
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
        ordered: Bool,
        depth: Int = 0
    ) -> (block: MarkdownListBlock, nextIndex: Int) {
        var cursor = index
        var items: [MarkdownListItem] = []
        var orderedStart: Int?

        while cursor < lines.count, !Task.isCancelled {
            let line = lines[cursor]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }

            if let item = listItem(line) {
                if item.indent < baseIndent {
                    break
                }

                if item.indent > baseIndent, depth < 24 {
                    guard !items.isEmpty else { break }
                    let nested = parseListLevel(
                        lines: lines,
                        index: cursor,
                        baseIndent: item.indent,
                        ordered: item.number != nil,
                        depth: depth + 1
                    )
                    items[items.count - 1].children.append(nested.block)
                    cursor = nested.nextIndex
                    continue
                }

                guard (item.number != nil) == ordered || depth == 24 else { break }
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

    private static func listItem(_ line: String) -> (indent: Int, number: Int?, text: String)? {
        let indent = leadingIndent(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
            return (indent, nil, String(trimmed.dropFirst(marker.count)).trimmed)
        }

        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.utf8.count <= 19,
              digits.endIndex < trimmed.endIndex,
              trimmed[digits.endIndex] == "." || trimmed[digits.endIndex] == ")",
              let number = Int(digits)
        else { return nil }
        let separator = trimmed.index(after: digits.endIndex)
        guard separator < trimmed.endIndex, trimmed[separator].isWhitespace else { return nil }
        return (indent, number, String(trimmed[trimmed.index(after: separator)...]).trimmed)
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
        while cursor < lines.count, !Task.isCancelled {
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
        // Avoid allocating a cell array for an ordinary prose or code line.
        guard let first = line.first(where: { !$0.isWhitespace }), "|:-".contains(first) else { return nil }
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

