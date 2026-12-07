import Foundation

/// The end of a reply that is still arriving, cut and closed so it draws as it
/// will read once whole, as desktop's `streamingMarkdown` does. A table header
/// waits for its delimiter row and a body row for its last cell, since either
/// shows as raw pipes or a ragged row until then; a marker with nothing after
/// it waits for its block; and what the last block has opened is closed, so a
/// link reads as its label until its target is whole.
enum MarkdownStreamingTail {
    private static let blockMarker = #/ {0,3}(#{1,6}|[-+*]( \[[ xX]?\]? ?)?|\d{1,9}[.)]?|`{1,2}|~{1,2})\s*/#
    private static let delimiterRow = #/ {0,3}\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*/#
    private static let linkTarget = #/!?\[([^\[\]]*)\](\([^)\s]*)?\z/#
    private static let linkLabel = #/!?\[([^\[\]]*)\z/#

    static func shown(_ source: String) -> String {
        var lines: [Substring] = []
        var starts: [String.Index] = []
        var start = source.startIndex
        while true {
            let end = source[start...].firstIndex(where: \.isNewline) ?? source.endIndex
            lines.append(source[start..<end])
            starts.append(start)
            guard end < source.endIndex else { break }
            start = source.index(after: end)
        }

        var fences = MarkdownFenceTracker()
        var table: Int?
        var block = source.startIndex
        for (index, line) in lines.enumerated() where !(index == lines.count - 1 && line.isEmpty) {
            let onFence = switch fences.advance(line: String(line)) {
            case .opened, .closed: true
            case .inside, .outside: false
            }
            if line.isEmpty || onFence {
                block = index + 1 < starts.count ? starts[index + 1] : source.endIndex
            }
            if fences.openFence != nil || !isTableRow(line) {
                table = nil
            } else if table == nil {
                table = index
            }
        }

        let cut = source[..<settledEnd(of: source, lines: lines, starts: starts, table: table)]
        guard fences.openFence == nil else { return String(cut) }
        return String(cut[..<block]) + closeInline(String(cut[block...]))
    }

    private static func settledEnd(of source: String, lines: [Substring], starts: [String.Index], table: Int?) -> String.Index {
        let last = lines.count - 1
        let end = lines[last].isEmpty ? last - 1 : last
        guard let table else {
            return lines[last].wholeMatch(of: blockMarker) == nil ? source.endIndex : starts[last]
        }
        if end == table { return starts[table] }
        let delimiter = lines[table + 1]
        let delimits = delimiter.wholeMatch(of: delimiterRow) != nil && cellCount(delimiter) == cellCount(lines[table])
        if end == last, end == table + 1, !(delimits && isClosed(delimiter)) { return starts[table] }
        if !delimits || end < last || end == table + 1 { return source.endIndex }
        return isClosed(lines[end]) && cellCount(lines[end]) >= cellCount(lines[table]) ? source.endIndex : starts[end]
    }

    private static func isTableRow(_ line: Substring) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        return indent <= 3 && line.dropFirst(indent).first == "|"
    }

    private static func isClosed(_ row: Substring) -> Bool {
        row.last { !$0.isWhitespace } == "|"
    }

    private static func cellCount(_ row: Substring) -> Int {
        var cells = row.trimmingCharacters(in: .whitespaces)[...]
        if cells.hasPrefix("|") { cells.removeFirst() }
        if cells.hasSuffix("|") { cells.removeLast() }
        return cells.split(separator: "|", omittingEmptySubsequences: false).count
    }

    private static func closeInline(_ block: String) -> String {
        var out = block
            .replacing(linkTarget) { $0.1 }
            .replacing(linkLabel) { $0.1 }
        if out.hasSuffix("*"), !out.hasSuffix("**") { out.removeLast() }
        if !out.filter({ $0 == "`" }).count.isMultiple(of: 2) {
            if out.hasSuffix("`") {
                out.removeLast()
            } else {
                out += "`"
            }
        }
        let outsideCode = out.split(separator: "`", omittingEmptySubsequences: false)
            .enumerated()
            .filter { $0.offset.isMultiple(of: 2) }
            .map(\.element)
            .joined(separator: " ")
        if !outsideCode.ranges(of: "**").count.isMultiple(of: 2) {
            if out.hasSuffix("**") {
                out.removeLast(2)
            } else {
                out = out.replacing(#/\s+\z/#, with: "") + "**"
            }
        }
        return out
    }
}
