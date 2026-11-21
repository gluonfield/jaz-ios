import Foundation

struct FileReference: Hashable, Sendable {
    var path: String
    var line: Int?
    var page: Int? = nil
    /// A spreadsheet's worksheet and cells, as `#Sheet!B7:D9` names them.
    var sheet: String? = nil
    var range: String? = nil

    var display: String {
        if let page {
            return "\(path)#page=\(page)"
        }
        let cells = [sheet, range].compactMap { $0 }.joined(separator: "!")
        if !cells.isEmpty {
            return "\(path)#\(cells)"
        }
        if let line {
            return "\(path):\(line)"
        }
        return path
    }
}

enum FileReferenceParser {
    private static let localURLScheme = "jaz-file-reference"
    private static let rawReferencePattern =
        #"(?:file:\/\/\/|\/)(?:[^\s<>(){}]+\/)+[^\s<>(){}]+\.(?:(?i:pdf|"#
        + DocumentFileResolver.spreadsheetExtensions.joined(separator: "|")
        + #")#[^\s<>(){}]+|[A-Za-z0-9][A-Za-z0-9]*)(?::\d+(?::\d+)?)?"#

    static func parse(_ value: String, requireAbsolute: Bool = true) -> FileReference? {
        var path = value.trimmed
        while let last = path.last, [")", ",", ".", ";"].contains(String(last)) {
            path.removeLast()
        }
        guard !path.isEmpty else { return nil }
        var fragment: String?
        if let hash = path.firstIndex(of: "#"), DocumentFileResolver.hasPlaces(String(path[..<hash])) {
            fragment = String(path[path.index(after: hash)...])
            path = String(path[..<hash])
        }

        if path.lowercased().hasPrefix("file://") {
            guard let url = URL(string: path), url.isFileURL else { return nil }
            path = url.path
        }

        let lineSplit = splitLineSuffix(from: path)
        path = lineSplit.path
        if requireAbsolute, !isAbsoluteFilePath(path) {
            return nil
        }

        var reference = FileReference(path: path, line: lineSplit.line)
        if let fragment {
            locate(fragment, in: &reference)
        }
        return reference
    }

    static func parseLoose(_ value: String) -> FileReference? {
        parse(value, requireAbsolute: false)
    }

    static func isAbsoluteFilePath(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.hasPrefix("//")
    }

    static func markdownLinkifyFileReferences(in source: String) -> String {
        guard source.contains("/") else { return source }
        var output = ""
        var plain = ""
        var inInlineCode = false
        var cursor = source.startIndex

        func flushPlain() {
            guard !plain.isEmpty else { return }
            output += linkifyPlainSegment(plain)
            plain = ""
        }

        while cursor < source.endIndex {
            if !inInlineCode, let linkEnd = markdownLinkEnd(in: source, at: cursor) {
                flushPlain()
                output += String(source[cursor..<linkEnd])
                cursor = linkEnd
                continue
            }

            let character = source[cursor]
            if character == "`" {
                if inInlineCode {
                    output.append(character)
                    inInlineCode = false
                } else {
                    flushPlain()
                    output.append(character)
                    inInlineCode = true
                }
                cursor = source.index(after: cursor)
                continue
            }

            if inInlineCode {
                output.append(character)
            } else {
                plain.append(character)
            }
            cursor = source.index(after: cursor)
        }

        flushPlain()
        return output
    }

    static func url(for reference: FileReference) -> URL? {
        var components = URLComponents()
        components.scheme = localURLScheme
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "path", value: reference.path),
            reference.line.map { URLQueryItem(name: "line", value: String($0)) },
            reference.page.map { URLQueryItem(name: "page", value: String($0)) },
            reference.sheet.map { URLQueryItem(name: "sheet", value: $0) },
            reference.range.map { URLQueryItem(name: "range", value: $0) }
        ].compactMap { $0 }
        return components.url
    }

    static func reference(from url: URL, requireAbsolute: Bool = true) -> FileReference? {
        if url.scheme == localURLScheme {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.queryItems?.first { $0.name == "path" }?.value?.trimmed ?? ""
            let line = components?.queryItems?.first { $0.name == "line" }?.value.flatMap(Int.init)
            guard !path.isEmpty else { return nil }
            return FileReference(
                path: path,
                line: line,
                page: pageNumber(in: components?.queryItems),
                sheet: components?.queryItems?.first { $0.name == "sheet" }?.value,
                range: components?.queryItems?.first { $0.name == "range" }?.value
            )
        }

        if url.isFileURL || (url.scheme == nil && url.host == nil) {
            guard var reference = parse(url.path, requireAbsolute: requireAbsolute) else { return nil }
            if let fragment = url.fragment(percentEncoded: true) {
                locate(fragment, in: &reference)
            }
            return reference
        }

        return parse(url.absoluteString.removingPercentEncoding ?? url.absoluteString, requireAbsolute: requireAbsolute)
    }

    /// Reads a `#` fragment as the place it names in the file: a PDF's page,
    /// or a spreadsheet's worksheet and cells as desktop's `resolveFileLink`
    /// reads them.
    private static func locate(_ fragment: String, in reference: inout FileReference) {
        if DocumentFileResolver.isPDF(reference.path) {
            reference.page = pageNumber(in: URLComponents(string: "?\(fragment)")?.queryItems)
        } else if DocumentFileResolver.isSpreadsheet(reference.path) {
            let selection = fragment.removingPercentEncoding ?? fragment
            let split = selection.lastIndex(of: "!")
            let cells = split.map { String(selection[selection.index(after: $0)...]) } ?? selection
            let range = cells.wholeMatch(of: /\$?[A-Za-z]+\$?[1-9][0-9]*(:\$?[A-Za-z]+\$?[1-9][0-9]*)?/) == nil ? nil : cells.uppercased()
            var sheet = split.map { String(selection[..<$0]) } ?? (range == nil ? selection : "")
            if sheet.count >= 2, sheet.hasPrefix("'"), sheet.hasSuffix("'") {
                sheet = String(sheet.dropFirst().dropLast())
            }
            sheet = sheet.replacingOccurrences(of: "''", with: "'")
            reference.sheet = sheet.isEmpty ? nil : sheet
            reference.range = range
        }
    }

    private static func pageNumber(in queryItems: [URLQueryItem]?) -> Int? {
        guard let page = queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init), page > 0 else { return nil }
        return page
    }

    private static func linkifyPlainSegment(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: rawReferencePattern) else { return value }
        let nsRange = NSRange(value.startIndex..<value.endIndex, in: value)
        var output = ""
        var lastIndex = value.startIndex

        for match in regex.matches(in: value, range: nsRange) {
            guard let range = Range(match.range, in: value) else { continue }
            let raw = String(value[range])
            guard let reference = parse(raw),
                  let url = url(for: reference)
            else { continue }

            output += String(value[lastIndex..<range.lowerBound])
            output += "[\(raw)](\(url.absoluteString))"
            lastIndex = range.upperBound
        }

        output += String(value[lastIndex..<value.endIndex])
        return output
    }

    private static func markdownLinkEnd(in source: String, at start: String.Index) -> String.Index? {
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
        return closingParenthesis(in: source, from: source.index(after: openDestination))
    }

    private static func closingBracket(in source: String, from start: String.Index) -> String.Index? {
        var cursor = start
        var escaped = false
        while cursor < source.endIndex {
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
            if character == "]" { return cursor }
        }
        return nil
    }

    private static func closingParenthesis(in source: String, from start: String.Index) -> String.Index? {
        var cursor = start
        var escaped = false
        var angleDestination = false
        var nestedParentheses = 0

        while cursor < source.endIndex {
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
                    return source.index(after: cursor)
                }
                nestedParentheses -= 1
            }
        }
        return nil
    }

    private static func splitLineSuffix(from value: String) -> (path: String, line: Int?) {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return (value, nil) }

        if parts.count >= 3,
           Int(parts[parts.count - 1]) != nil,
           let line = Int(parts[parts.count - 2]) {
            return (parts.dropLast(2).joined(separator: ":"), line)
        }

        guard let last = parts.last,
              let line = Int(last)
        else { return (value, nil) }
        return (parts.dropLast().joined(separator: ":"), line)
    }
}
