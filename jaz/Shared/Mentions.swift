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
        activeTrigger(in: text, at: text.endIndex, allowedSigils: allowedSigils)
    }

    static func activeTrigger(
        in text: String, at caret: String.Index, allowedSigils: Set<Character> = ["@", "$"]
    ) -> ActiveMentionTrigger? {
        guard caret > text.startIndex, caret <= text.endIndex else { return nil }
        let beforeCaret = text[..<caret]
        let start = beforeCaret.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        let word = text[start..<caret]
        guard let sigil = word.first, allowedSigils.contains(sigil),
              !word.dropFirst().contains(where: allowedSigils.contains) else { return nil }
        return ActiveMentionTrigger(
            sigil: sigil,
            startOffset: text.distance(from: text.startIndex, to: word.startIndex),
            query: String(word.dropFirst())
        )
    }

    static func activeFileTrigger(atEndOf text: String) -> ActiveMentionTrigger? {
        activeTrigger(atEndOf: text, allowedSigils: ["@"])
    }

    static func insert(_ suggestion: InlineMentionToken, into text: String, replacing trigger: ActiveMentionTrigger) -> String {
        replacingQuery(in: text, trigger: trigger, with: suggestion.display).text
    }

    static func replacingQuery(
        in text: String, trigger: ActiveMentionTrigger, with display: String
    ) -> (text: String, caret: Int) {
        let start = text.index(text.startIndex, offsetBy: trigger.startOffset)
        let queryEnd = text.index(start, offsetBy: 1 + trigger.query.count)
        let tail = text[queryEnd...]
        // Replace the entire word when completing a selection in the middle of a query.
        let suffix = tail.drop(while: isPathCharacter)
        let prefix = String(text[..<start]) + display
        if suffix.isEmpty { return (prefix + " ", prefix.count + 1) }
        return (prefix + suffix, prefix.count + (suffix.first == " " ? 1 : 0))
    }

    /// Drafts use the display text as a key. Two resources with the same name
    /// need distinct displays so the later selection cannot retarget the first.
    static func distinctDisplay(
        for token: InlineMentionToken, among tokens: [String: InlineMentionToken]
    ) -> InlineMentionToken {
        var candidate = token
        var suffix = 2
        while let existing = tokens[candidate.display], existing.expansion != token.expansion {
            candidate.display = "\(token.display) (\(suffix))"
            suffix += 1
        }
        return candidate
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

    private nonisolated static func isPathCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "." || character == "/" || character == "\\" || character == "-"
    }
}

struct ComposerDraft: Hashable, Sendable {
    private(set) var text: String
    private(set) var tokens: [String: InlineMentionToken]

    init(text: String = "", tokens: [String: InlineMentionToken] = [:]) {
        self.text = text
        self.tokens = tokens
        edit(text)
    }

    var visibleTokens: [InlineMentionToken] {
        tokens.values.sorted { $0.display.localizedStandardCompare($1.display) == .orderedAscending }
    }

    mutating func edit(_ text: String) {
        self.text = text
        let used = MentionCodec.segmentDisplayText(text, tokens: Array(tokens.values)).compactMap(\.token)
        tokens = Dictionary(used.map { ($0.display, $0) }, uniquingKeysWith: { first, _ in first })
    }

    mutating func insert(_ token: InlineMentionToken, replacing trigger: ActiveMentionTrigger) -> Int {
        let token = MentionCodec.distinctDisplay(for: token, among: tokens)
        let result = MentionCodec.replacingQuery(in: text, trigger: trigger, with: token.display)
        tokens[token.display] = token
        edit(result.text)
        return result.caret
    }

    mutating func remove(_ token: InlineMentionToken) {
        var output = ""
        var skipLeadingWhitespace = false
        // Match the entire draft's tokens so a shorter label cannot consume a longer one.
        for segment in MentionCodec.segmentDisplayText(text, tokens: Array(tokens.values)) {
            if segment.token == token {
                skipLeadingWhitespace = output.isEmpty || output.last?.isWhitespace == true
            } else {
                output += skipLeadingWhitespace ? String(segment.text.drop(while: \.isWhitespace)) : segment.text
                skipLeadingWhitespace = false
            }
        }
        edit(output)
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
