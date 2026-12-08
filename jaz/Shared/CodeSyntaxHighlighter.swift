import SwiftUI

private final class CodeSyntaxCacheEntry {
    let value: AttributedString

    init(value: AttributedString) {
        self.value = value
    }
}

enum CodeSyntaxHighlighter {
    private static let cache: NSCache<NSString, CodeSyntaxCacheEntry> = {
        let cache = NSCache<NSString, CodeSyntaxCacheEntry>()
        cache.countLimit = 4_000
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private static let maxHighlightedCharacters = 120_000

    static func attributedText(
        _ text: String,
        language: String? = nil,
        path: String? = nil,
        fontSize: CGFloat = 12
    ) -> AttributedString {
        guard text.count <= maxHighlightedCharacters else {
            return plain(text, fontSize: fontSize)
        }

        let languageKey = normalizedLanguage(language: language, path: path)
        let key = cacheKey(kind: "text", language: languageKey, fontSize: fontSize, text: text)
        if let cached = cache.object(forKey: key) {
            return cached.value
        }

        var value = AttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            value += attributedLine(line, language: languageKey, fontSize: fontSize)
            if index < lines.count - 1 {
                value += segment("\n", role: .base, fontSize: fontSize)
            }
        }

        cache.setObject(
            CodeSyntaxCacheEntry(value: value),
            forKey: key,
            cost: max(1, text.utf16.count * 4 + value.runs.count * 160)
        )
        return value
    }

    static func attributedLine(
        _ line: String,
        language: String? = nil,
        path: String? = nil,
        fontSize: CGFloat = 12
    ) -> AttributedString {
        let languageKey = normalizedLanguage(language: language, path: path)
        let key = cacheKey(kind: "line", language: languageKey, fontSize: fontSize, text: line)
        if let cached = cache.object(forKey: key) {
            return cached.value
        }

        let value = highlightedLine(line, language: languageKey, fontSize: fontSize)
        cache.setObject(
            CodeSyntaxCacheEntry(value: value),
            forKey: key,
            cost: max(1, line.utf16.count * 4 + value.runs.count * 160)
        )
        return value
    }

    static func normalizedLanguage(language: String?, path: String?) -> String {
        let explicit = language?.trimmed.lowercased().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        if !explicit.isEmpty {
            return canonicalLanguage(explicit)
        }

        let ext = (path ?? "")
            .split(separator: "/")
            .last?
            .split(separator: ".")
            .last
            .map { String($0).lowercased() } ?? ""
        return canonicalLanguage(ext)
    }

    private static func highlightedLine(_ line: String, language: String, fontSize: CGFloat) -> AttributedString {
        guard !line.isEmpty, language != "plain" else {
            return plain(line, fontSize: fontSize)
        }

        let languageKeywords = keywords(for: language)
        var output = AttributedString()
        var cursor = line.startIndex
        while cursor < line.endIndex {
            if let marker = commentMarker(in: line, at: cursor, language: language) {
                output += segment(String(line[cursor..<line.endIndex]), role: .comment, fontSize: fontSize)
                cursor = line.index(cursor, offsetBy: marker.count)
                cursor = line.endIndex
                continue
            }

            let character = line[cursor]
            if isStringDelimiter(character, language: language) {
                let end = stringEnd(in: line, from: cursor, delimiter: character)
                output += segment(String(line[cursor..<end]), role: .string, fontSize: fontSize)
                cursor = end
                continue
            }

            if character.isNumber {
                let end = numberEnd(in: line, from: cursor)
                output += segment(String(line[cursor..<end]), role: .number, fontSize: fontSize)
                cursor = end
                continue
            }

            if isIdentifierStart(character) {
                let end = identifierEnd(in: line, from: cursor)
                let word = String(line[cursor..<end])
                output += segment(word, role: role(for: word, keywords: languageKeywords), fontSize: fontSize)
                cursor = end
                continue
            }

            output += segment(String(character), role: punctuation.contains(character) ? .punctuation : .base, fontSize: fontSize)
            cursor = line.index(after: cursor)
        }

        return output
    }

    private enum Role {
        case base
        case comment
        case keyword
        case literal
        case number
        case punctuation
        case string
        case type
    }

    private static func segment(_ text: String, role: Role, fontSize: CGFloat) -> AttributedString {
        var value = AttributedString(text)
        value.font = JazFont.mono(fontSize)
        value.foregroundColor = color(for: role)
        return value
    }

    private static func plain(_ text: String, fontSize: CGFloat) -> AttributedString {
        segment(text, role: .base, fontSize: fontSize)
    }

    private static func color(for role: Role) -> Color {
        switch role {
        case .base: return JazTheme.ink2
        case .comment: return JazTheme.ink3
        case .keyword: return JazTheme.primaryStrong
        case .literal: return JazTheme.accent
        case .number: return JazTheme.accent
        case .punctuation: return JazTheme.ink3
        case .string: return JazTheme.ok
        case .type: return JazTheme.primary
        }
    }

    private static func canonicalLanguage(_ value: String) -> String {
        switch value {
        case "bash", "sh", "shell", "zsh": return "shell"
        case "c++", "cc", "cpp", "cxx", "hpp", "hxx": return "cpp"
        case "c#", "cs": return "csharp"
        case "css", "scss", "sass": return "css"
        case "go": return "go"
        case "h", "m", "mm", "c": return "c"
        case "html", "htm", "xml", "svg": return "markup"
        case "java": return "java"
        case "js", "javascript", "jsx", "mjs", "cjs": return "javascript"
        case "json", "jsonc": return "json"
        case "kt", "kts", "kotlin": return "kotlin"
        case "md", "markdown": return "markdown"
        case "php": return "php"
        case "py", "python": return "python"
        case "rb", "ruby": return "ruby"
        case "rs", "rust": return "rust"
        case "sql": return "sql"
        case "swift": return "swift"
        case "ts", "tsx", "typescript": return "typescript"
        case "yaml", "yml": return "yaml"
        default: return "plain"
        }
    }

    private static func role(for word: String, keywords: Set<String>) -> Role {
        let normalized = word.lowercased()
        if literals.contains(normalized) {
            return .literal
        }
        if typeNames.contains(word) || typeNames.contains(normalized) {
            return .type
        }
        if keywords.contains(normalized) {
            return .keyword
        }
        return .base
    }

    private static func keywords(for language: String) -> Set<String> {
        switch language {
        case "swift":
            return commonKeywords.union([
                "actor", "associatedtype", "convenience", "deinit", "didset", "dynamic",
                "extension", "fileprivate", "final", "func", "guard", "inout", "is",
                "mutating", "nonisolated", "open", "operator", "override", "private",
                "protocol", "public", "rethrows", "self", "some", "struct", "subscript",
                "super", "throws", "typealias", "where", "willset"
            ])
        case "javascript", "typescript":
            return commonKeywords.union([
                "abstract", "as", "declare", "delete", "extends", "from", "function",
                "implements", "instanceof", "interface", "keyof", "namespace", "new",
                "readonly", "satisfies", "typeof", "void", "yield"
            ])
        case "python":
            return commonKeywords.union([
                "and", "as", "assert", "async", "await", "def", "del", "elif", "except",
                "finally", "from", "global", "import", "is", "lambda", "nonlocal", "not",
                "or", "pass", "raise", "with", "yield"
            ])
        case "go":
            return commonKeywords.union([
                "chan", "defer", "fallthrough", "func", "go", "goto", "interface", "map",
                "package", "range", "select", "struct", "type"
            ])
        case "rust":
            return commonKeywords.union([
                "as", "crate", "dyn", "impl", "let", "macro", "match", "mod", "move",
                "mut", "pub", "ref", "self", "trait", "unsafe", "use", "where"
            ])
        case "java", "kotlin", "c", "cpp", "csharp", "php":
            return commonKeywords.union([
                "abstract", "class", "const", "extends", "final", "implements", "interface",
                "namespace", "new", "operator", "package", "protected", "public", "static",
                "template", "this", "using", "virtual"
            ])
        case "sql":
            return [
                "alter", "and", "as", "by", "case", "create", "delete", "drop", "else",
                "end", "from", "group", "having", "in", "insert", "into", "join", "left",
                "limit", "not", "null", "on", "or", "order", "right", "select", "set",
                "table", "then", "update", "values", "when", "where"
            ]
        default:
            return commonKeywords
        }
    }

    private static let commonKeywords: Set<String> = [
        "await", "break", "case", "catch", "continue", "default", "do", "else", "enum",
        "for", "if", "import", "in", "return", "switch", "throw", "try", "var", "while"
    ]

    private static let literals: Set<String> = [
        "false", "nil", "none", "null", "true", "undefined"
    ]

    private static let typeNames: Set<String> = [
        "Any", "Bool", "Boolean", "CGFloat", "Data", "Date", "Dict", "Dictionary",
        "Double", "Error", "Float", "Int", "Integer", "List", "Map", "Number",
        "Object", "Optional", "Result", "Set", "String", "URL", "Void", "array",
        "bool", "boolean", "dict", "double", "float", "int", "string", "void"
    ]

    private static let punctuation: Set<Character> = [
        "{", "}", "[", "]", "(", ")", ".", ",", ":", ";", "<", ">", "=", "+", "-", "*", "/", "|", "&", "!", "?"
    ]

    private static func commentMarker(in line: String, at index: String.Index, language: String) -> String? {
        switch language {
        case "python", "ruby", "shell", "yaml":
            return line[index] == "#" ? "#" : nil
        case "sql":
            return line[index...].hasPrefix("--") ? "--" : nil
        case "markup":
            return line[index...].hasPrefix("<!--") ? "<!--" : nil
        case "css":
            return line[index...].hasPrefix("/*") ? "/*" : nil
        default:
            return line[index...].hasPrefix("//") || line[index...].hasPrefix("/*") ? String(line[index..<line.index(index, offsetBy: 2)]) : nil
        }
    }

    private static func isStringDelimiter(_ character: Character, language: String) -> Bool {
        if language == "markup" { return character == "\"" || character == "'" }
        if language == "json" { return character == "\"" }
        return character == "\"" || character == "'" || character == "`"
    }

    private static func stringEnd(in line: String, from start: String.Index, delimiter: Character) -> String.Index {
        var cursor = line.index(after: start)
        var escaped = false
        while cursor < line.endIndex {
            let character = line[cursor]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == delimiter {
                return line.index(after: cursor)
            }
            cursor = line.index(after: cursor)
        }
        return line.endIndex
    }

    private static func numberEnd(in line: String, from start: String.Index) -> String.Index {
        var cursor = start
        while cursor < line.endIndex {
            let character = line[cursor]
            guard character.isNumber || character == "." || character == "_" else { break }
            cursor = line.index(after: cursor)
        }
        return cursor
    }

    private static func identifierEnd(in line: String, from start: String.Index) -> String.Index {
        var cursor = start
        while cursor < line.endIndex, isIdentifierPart(line[cursor]) {
            cursor = line.index(after: cursor)
        }
        return cursor
    }

    private static func isIdentifierStart(_ character: Character) -> Bool {
        character.isLetter || character == "_" || character == "$" || character == "@"
    }

    private static func isIdentifierPart(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$" || character == "@"
    }

    private static func cacheKey(kind: String, language: String, fontSize: CGFloat, text: String) -> NSString {
        NSString(string: "\(kind)\u{1D}\(language)\u{1D}\(fontSize)\u{1D}\(text)")
    }
}
