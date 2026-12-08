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
