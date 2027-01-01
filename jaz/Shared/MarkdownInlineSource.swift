import Foundation

nonisolated enum MarkdownInlineSource {
    static func linkifyKnownSkills(_ source: String, sortedSkills: [SkillInfo]) -> String {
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

    private static func canStartSkillToken(_ characters: [Character], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = characters[index - 1]
        return !(previous.isLetter || previous.isNumber || previous == "_" || previous == "[" || previous == "\\" || previous == "-")
    }

    private static func matchesSkill(_ skill: SkillInfo, characters: [Character], at index: Int) -> Bool {
        let token = Array("$\(skill.name)")
        guard index + token.count <= characters.count else { return false }
        guard Array(characters[index..<(index + token.count)]) == token else { return false }
        let after = index + token.count
        guard after < characters.count else { return true }
        let next = characters[after]
        return !(next.isLetter || next.isNumber || next == "_" || next == "-")
    }

}

/// Parse each complete inline span before splitting its display text. Runs
/// retain their emphasis, code intent and link destination in every piece.
nonisolated struct MarkdownInlineRequest: Equatable, Sendable {
    var source: String
    var baseURL: URL?
    var skills: [SkillInfo]

    enum Fragment: Sendable {
        case syntax(AttributedString)
        case mention(String, Mention)

        var text: String {
            switch self {
            case let .syntax(value): String(value.characters)
            case let .mention(value, _): value
            }
        }
    }

    enum Row: Sendable {
        case text([Fragment])
        case math(String)
    }

    func prepare() -> [Row] {
        let linked = FileReferenceParser.markdownLinkifyFileReferences(
            in: MarkdownInlineSource.linkifyKnownSkills(source, sortedSkills: skills)
        )
        var rows: [Row] = []
        var fragments: [Fragment] = []
        var fragmentBytes = 0

        func flush() {
            guard !fragments.isEmpty else { return }
            rows.append(.text(fragments))
            fragments = []
            fragmentBytes = 0
        }

        func append(_ fragment: Fragment, bytes: Int) {
            if fragmentBytes + bytes > TranscriptTextBudget.inlineBytes { flush() }
            fragments.append(fragment)
            fragmentBytes += bytes
        }

        for segment in MentionCodec.decode(linked) {
            guard !Task.isCancelled else { return [] }
            if let mention = segment.mention {
                for piece in TranscriptTextBudget.pieces(segment.text) {
                    append(.mention(piece, mention), bytes: piece.utf8.count)
                }
                continue
            }
            for inline in InlineMathSegmenter.parse(segment.text) {
                guard !Task.isCancelled else { return [] }
                if inline.isMath, inline.text.utf8.count <= TranscriptTextBudget.inlineBytes {
                    flush()
                    rows.append(.math(inline.text))
                    continue
                }

                let syntax = inline.isMath
                    ? AttributedString("\\(" + inline.text + "\\)")
                    : MarkdownInlineStyle.syntax(inline.text, baseURL: baseURL)
                for range in TranscriptTextBudget.ranges(in: syntax.characters) {
                    let piece = AttributedString(syntax[range])
                    append(.syntax(piece), bytes: String(piece.characters).utf8.count)
                }
            }
        }
        flush()
        return rows
    }
}

nonisolated extension MarkdownInlineSource {
    nonisolated struct Link {
        let text: Substring
        let label: Substring
        let destination: Substring
    }

    /// Skip over complete links and code spans when looking for file paths
    /// or images in the surrounding prose.
    static func scan(_ source: String, onCode: (Substring) -> Void = { _ in }, onLink: (Link) -> Void) {
        var cursor = source.startIndex
        while cursor < source.endIndex, !Task.isCancelled {
            switch source[cursor] {
            case "\\":
                cursor = source.index(cursor, offsetBy: 2, limitedBy: source.endIndex) ?? source.endIndex
            case "`":
                let ticks = source[cursor...].prefix { $0 == "`" }
                if let end = codeEnd(in: source[ticks.endIndex...], ticks: ticks.count) {
                    onCode(source[cursor..<end])
                    cursor = end
                } else {
                    cursor = ticks.endIndex
                }
            case "!", "[":
                if let link = link(in: source, at: cursor) {
                    onLink(link)
                    cursor = link.text.endIndex
                } else {
                    cursor = source.index(after: cursor)
                }
            default:
                cursor = source.index(after: cursor)
            }
        }
    }

    private static func codeEnd(in text: Substring, ticks: Int) -> String.Index? {
        var remaining = text
        while let start = remaining.firstIndex(of: "`"), !Task.isCancelled {
            let run = remaining[start...].prefix { $0 == "`" }
            if run.count == ticks { return run.endIndex }
            remaining = remaining[run.endIndex...]
        }
        return nil
    }

    private static func link(in source: String, at start: String.Index) -> Link? {
        var labelStart = start

        if source[start] == "!" {
            let next = source.index(after: start)
            guard next < source.endIndex, source[next] == "[" else { return nil }
            labelStart = next
        } else {
            guard source[start] == "[" else { return nil }
        }

        guard let labelEnd = closingBracket(in: source, from: source.index(after: labelStart)) else {
            return nil
        }
        let openDestination = source.index(after: labelEnd)
        guard openDestination < source.endIndex, source[openDestination] == "(" else {
            return nil
        }
        let destinationStart = source.index(after: openDestination)
        guard let end = closingParenthesis(in: source, from: destinationStart) else { return nil }
        return Link(
            text: source[start...end],
            label: source[source.index(after: labelStart)..<labelEnd],
            destination: source[destinationStart..<end]
        )
    }

    private static func closingBracket(in source: String, from start: String.Index) -> String.Index? {
        var cursor = start
        var escaped = false
        while cursor < source.endIndex, !Task.isCancelled {
            let character = source[cursor]
            defer { cursor = source.index(after: cursor) }

            if escaped {
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if character.isNewline || character == "[" { return nil }
            if character == "]" { return cursor }
        }
        return nil
    }

    private static func closingParenthesis(in source: String, from start: String.Index) -> String.Index? {
        var cursor = start
        var escaped = false
        var angleDestination = false
        var nestedParentheses = 0

        while cursor < source.endIndex, !Task.isCancelled {
            let character = source[cursor]
            defer { cursor = source.index(after: cursor) }

            if escaped {
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if character == "\n" { return nil }

            if character == "<", nestedParentheses == 0 {
                angleDestination = true
                continue
            }
            if character == ">", angleDestination {
                angleDestination = false
                continue
            }
            guard !angleDestination else { continue }

            if character == "(" {
                nestedParentheses += 1
                continue
            }
            if character == ")" {
                if nestedParentheses == 0 {
                    return cursor
                }
                nestedParentheses -= 1
            }
        }
        return nil
    }
}
