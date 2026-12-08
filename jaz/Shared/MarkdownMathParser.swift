import Foundation

nonisolated struct MarkdownMathBlockParse: Equatable {
    var expression: String
    var nextIndex: Int
}

nonisolated enum MarkdownMathParser {
    static func parseBlock(lines: [String], index: Int) -> MarkdownMathBlockParse? {
        parseDelimitedBlock(lines: lines, index: index, opening: "$$", closing: "$$")
            ?? parseDelimitedBlock(lines: lines, index: index, opening: "\\[", closing: "\\]")
    }

    private static func parseDelimitedBlock(
        lines: [String],
        index: Int,
        opening: String,
        closing: String
    ) -> MarkdownMathBlockParse? {
        guard lines.indices.contains(index) else { return nil }
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(opening) else { return nil }

        let afterOpening = String(trimmed.dropFirst(opening.count))
        if let closeRange = afterOpening.range(of: closing) {
            let expression = String(afterOpening[..<closeRange.lowerBound]).trimmed
            return expression.isEmpty
                ? nil
                : MarkdownMathBlockParse(expression: expression, nextIndex: index + 1)
        }

        var expressionLines: [String] = []
        if !afterOpening.trimmed.isEmpty {
            expressionLines.append(afterOpening)
        }

        var cursor = index + 1
        while cursor < lines.count, !Task.isCancelled {
            let current = lines[cursor]
            if let closeRange = current.range(of: closing) {
                let beforeClose = String(current[..<closeRange.lowerBound])
                if !beforeClose.trimmed.isEmpty {
                    expressionLines.append(beforeClose)
                }
                let expression = expressionLines.joined(separator: "\n").trimmed
                return expression.isEmpty
                    ? nil
                    : MarkdownMathBlockParse(expression: expression, nextIndex: cursor + 1)
            }
            expressionLines.append(current)
            cursor += 1
        }

        let expression = expressionLines.joined(separator: "\n").trimmed
        return expression.isEmpty
            ? nil
            : MarkdownMathBlockParse(expression: expression, nextIndex: cursor)
    }
}
