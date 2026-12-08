import SwiftUI
import UIKit

nonisolated struct Mention: Hashable, Sendable {
    var sigil: Character
    var name: String
    var target: String

    @MainActor var botID: String? {
        BotDirectory.botID(fromTarget: target)
    }
}

nonisolated struct MentionSegment: Hashable, Sendable {
    var text: String
    var mention: Mention?
}

struct InlineMentionToken: Codable, Hashable, Sendable {
    var display: String
    var expansion: String
}

struct TextFindHighlight: Hashable, Sendable {
    var query: String
    var active: Bool
    var activeOccurrence: Int?
    var occurrenceOffset = 0

    var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func offset(by count: Int) -> TextFindHighlight {
        guard count > 0 else { return self }
        var copy = self
        copy.occurrenceOffset += count
        return copy
    }
}

enum TextFindHighlighter {
    static func apply(to attributed: inout AttributedString, highlight: TextFindHighlight?) {
        guard let highlight else { return }
        let needle = highlight.normalizedQuery
        guard !needle.isEmpty else { return }

        var cursor = attributed.startIndex
        var occurrence = 0
        while cursor < attributed.endIndex,
              let range = attributed[cursor..<attributed.endIndex].range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive]
              ) {
            let activeOccurrence = highlight.activeOccurrence
            let globalOccurrence = highlight.occurrenceOffset + occurrence
            let isActive = highlight.active && (activeOccurrence == nil || activeOccurrence == globalOccurrence)
            attributed[range].backgroundColor = backgroundColor(active: isActive)
            occurrence += 1
            cursor = range.upperBound
        }
    }

    static func occurrenceCount(in text: String, highlight: TextFindHighlight?) -> Int {
        guard let highlight else { return 0 }
        return occurrenceCount(in: text, query: highlight.normalizedQuery)
    }

    static func contains(in text: String, highlight: TextFindHighlight?) -> Bool {
        occurrenceCount(in: text, highlight: highlight) > 0
    }

    static func backgroundColor(in text: String, highlight: TextFindHighlight?) -> Color? {
        guard let highlight else { return nil }
        let count = occurrenceCount(in: text, highlight: highlight)
        guard count > 0 else { return nil }
        guard highlight.active else { return backgroundColor(active: false) }
        guard let activeOccurrence = highlight.activeOccurrence else {
            return backgroundColor(active: true)
        }
        let localOccurrence = activeOccurrence - highlight.occurrenceOffset
        return backgroundColor(active: (0..<count).contains(localOccurrence))
    }

    static func occurrenceCount(in text: String, query: String) -> Int {
        let needle = query.trimmed
        guard !needle.isEmpty, !text.isEmpty else { return 0 }

        var count = 0
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: cursor..<text.endIndex
              ) {
            count += 1
            cursor = range.upperBound
        }
        return count
    }

    private static func backgroundColor(active: Bool) -> Color {
        active
            ? JazTheme.accent.opacity(0.52)
            : JazTheme.accentSoft.opacity(0.78)
    }
}

struct ActiveMentionTrigger: Hashable, Sendable {
    var sigil: Character
    var startOffset: Int
    var query: String
}

enum MentionCodec {
    static func plainText(_ text: String) -> String {
        decode(text).map(\.text).joined()
    }

    nonisolated static func encode(sigil: Character, name: String, target: String) -> String {
        let destination = target.contains(where: \.isWhitespace) ? "<\(target)>" : target
        return "[\(sigil)\(name)](\(destination))"
    }

    nonisolated static func decode(_ text: String) -> [MentionSegment] {
        var segments: [MentionSegment] = []
        var plainStart = text.startIndex
        var cursor = text.startIndex

        while cursor < text.endIndex {
            if let parsed = parseMention(in: text, at: cursor) {
                if plainStart < cursor {
                    segments.append(MentionSegment(text: String(text[plainStart..<cursor])))
                }
                let display = "\(parsed.mention.sigil)\(parsed.mention.name)"
                segments.append(MentionSegment(text: display, mention: parsed.mention))
                cursor = parsed.end
                plainStart = cursor
            } else {
                cursor = text.index(after: cursor)
            }
        }

        if plainStart < text.endIndex {
            segments.append(MentionSegment(text: String(text[plainStart..<text.endIndex])))
        }
        return segments
    }

    static func activeTrigger(atEndOf text: String, allowedSigils: Set<Character> = ["@", "$"]) -> ActiveMentionTrigger? {
        let characters = Array(text)
        guard !characters.isEmpty else { return nil }
        var index = characters.count - 1
        if characters[index].isWhitespace { return nil }

        while index >= 0 {
            let character = characters[index]
            if character.isWhitespace { return nil }
            if allowedSigils.contains(character) {
                if index > 0, !characters[index - 1].isWhitespace {
                    return nil
                }
                return ActiveMentionTrigger(
                    sigil: character,
                    startOffset: index,
                    query: String(characters[(index + 1)..<characters.count])
                )
            }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }

    static func activeFileTrigger(atEndOf text: String) -> ActiveMentionTrigger? {
        activeTrigger(atEndOf: text, allowedSigils: ["@"])
    }

    static func insert(_ suggestion: InlineMentionToken, into text: String, replacing trigger: ActiveMentionTrigger) -> String {
        let characters = Array(text)
        let prefix = String(characters[..<trigger.startOffset])
        return "\(prefix)\(suggestion.display) "
    }

    static func fileTokens(from index: WorkspaceFileIndex) -> [InlineMentionToken] {
        guard !index.root.isEmpty else { return [] }
        return index.entries.map { entry in
            let target = index.root.hasSuffix("/")
                ? "\(index.root)\(entry.path)"
                : "\(index.root)/\(entry.path)"
            let display = "@\(entry.path)"
            return InlineMentionToken(
                display: display,
                expansion: encode(sigil: "@", name: entry.path, target: target)
            )
        }
    }

    static func skillTokens(from skills: [SkillInfo]) -> [InlineMentionToken] {
        skills.map { skill in
            InlineMentionToken(
                display: "$\(skill.name)",
                expansion: encode(sigil: "$", name: skill.name, target: skill.path)
            )
        }
    }

    static func expandMentions(
        in text: String,
        insertedTokens: [String: InlineMentionToken],
        fileIndex: WorkspaceFileIndex?,
        skills: [SkillInfo] = []
    ) -> String {
        var tokens = insertedTokens
        if let fileIndex {
            for token in fileTokens(from: fileIndex) where tokens[token.display] == nil {
                tokens[token.display] = token
            }
        }
        for token in skillTokens(from: skills) where tokens[token.display] == nil {
            tokens[token.display] = token
        }
        guard !tokens.isEmpty else { return text }
        return segmentDisplayText(text, tokens: Array(tokens.values))
            .map { segment in
                segment.token?.expansion ?? segment.text
            }
            .joined()
    }

    static func remove(_ token: InlineMentionToken, from text: String) -> String {
        let segments = segmentDisplayText(text, tokens: [token])
        var output = ""
        var skipLeadingWhitespace = false

        for segment in segments {
            if segment.token != nil {
                skipLeadingWhitespace = output.isEmpty || output.last?.isWhitespace == true
                continue
            }

            var part = segment.text
            if skipLeadingWhitespace {
                part.removeLeadingWhitespace()
                skipLeadingWhitespace = false
            }
            output += part
        }

        return output
    }

    static func segmentDisplayText(_ text: String, tokens: [InlineMentionToken]) -> [(text: String, token: InlineMentionToken?)] {
        guard !tokens.isEmpty, !text.isEmpty else {
            return text.isEmpty ? [] : [(text, nil)]
        }

        let sorted = tokens.sorted { lhs, rhs in
            if lhs.display.count != rhs.display.count {
                return lhs.display.count > rhs.display.count
            }
            return lhs.display < rhs.display
        }

        var segments: [(text: String, token: InlineMentionToken?)] = []
        var plainStart = text.startIndex
        var cursor = text.startIndex

        while cursor < text.endIndex {
            if let token = sorted.first(where: { isToken($0.display, in: text, at: cursor) }) {
                if plainStart < cursor {
                    segments.append((String(text[plainStart..<cursor]), nil))
                }
                segments.append((token.display, token))
                cursor = text.index(cursor, offsetBy: token.display.count)
                plainStart = cursor
            } else {
                cursor = text.index(after: cursor)
            }
        }

        if plainStart < text.endIndex {
            segments.append((String(text[plainStart..<text.endIndex]), nil))
        }

        return segments
    }

    private nonisolated static func parseMention(in text: String, at start: String.Index) -> (mention: Mention, end: String.Index)? {
        guard text[start] == "[" else { return nil }
        let sigilIndex = text.index(after: start)
        guard sigilIndex < text.endIndex else { return nil }
        let sigil = text[sigilIndex]
        guard sigil == "$" || sigil == "@" else { return nil }
        let nameStart = text.index(after: sigilIndex)
        guard let labelEnd = text[nameStart...].firstIndex(where: { $0 == "]" || $0 == "[" || $0.isNewline }),
              labelEnd > nameStart, text[labelEnd] == "]" else { return nil }
        let opening = text.index(after: labelEnd)
        guard opening < text.endIndex, text[opening] == "(" else { return nil }
        let name = String(text[nameStart..<labelEnd])
        let targetStart = text.index(after: opening)
        guard let targetEnd = text[targetStart...].firstIndex(where: { $0 == ")" || $0.isNewline }),
              text[targetEnd] == ")" else { return nil }
        var target = String(text[targetStart..<targetEnd])
        if target.hasPrefix("<"), target.hasSuffix(">") {
            target.removeFirst()
            target.removeLast()
        }
        guard !target.isEmpty, !target.contains("\n") else { return nil }

        return (
            mention: Mention(sigil: sigil, name: name, target: target),
            end: text.index(after: targetEnd)
        )
    }

    private static func isToken(_ display: String, in text: String, at start: String.Index) -> Bool {
        guard text[start...].hasPrefix(display) else { return false }
        if start > text.startIndex {
            let before = text[text.index(before: start)]
            if !before.isWhitespace {
                return false
            }
        }
        let afterIndex = text.index(start, offsetBy: display.count)
        guard afterIndex < text.endIndex else { return true }
        return !isPathCharacter(text[afterIndex])
    }

    private static func isPathCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "." || character == "/" || character == "\\" || character == "-"
    }
}

private extension String {
    mutating func removeLeadingWhitespace() {
        while first?.isWhitespace == true {
            removeFirst()
        }
    }
}

enum MentionTextStyle {
    static func attributedToken(_ text: String, mention: Mention, fontSize: CGFloat) -> AttributedString {
        var attributed = AttributedString(text)
        if mention.botID != nil {
            // A bot reads as a name and opens its chat.
            attributed.font = JazFont.ui(fontSize, weight: .semibold)
            attributed.uiKit.font = JazFont.uiFont(fontSize, weight: .semibold)
            attributed.link = URL(string: mention.target)
        } else {
            attributed.font = JazFont.mono(fontSize - 1, weight: .medium)
            attributed.uiKit.font = JazFont.uiMono(fontSize - 1, weight: .medium)
        }
        attributed.foregroundColor = JazTheme.primaryStrong
        attributed.backgroundColor = JazTheme.primarySoft.opacity(0.82)
        return attributed
    }
}

struct MentionText: View {
    var text: String
    var fontSize: CGFloat = 14
    var findHighlight: TextFindHighlight?

    var body: some View {
        Text(Self.attributed(text, fontSize: fontSize, findHighlight: findHighlight))
            .lineSpacing(4)
            .textSelection(.enabled)
    }

    static func attributed(_ text: String, fontSize: CGFloat, findHighlight: TextFindHighlight? = nil) -> AttributedString {
        var value = AttributedString()
        for segment in MentionCodec.decode(text) {
            if let mention = segment.mention {
                value += MentionTextStyle.attributedToken(segment.text, mention: mention, fontSize: fontSize)
            } else {
                value += MarkdownInlineStyle.attributedString(segment.text, fontSize: fontSize)
            }
        }
        TextFindHighlighter.apply(to: &value, highlight: findHighlight)
        return value
    }
}
