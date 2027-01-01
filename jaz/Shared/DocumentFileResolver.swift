import SwiftUI

enum MarkdownArtifactMode: Equatable {
    case source
    case preview
    case live
}

extension EnvironmentValues {
    @Entry var markdownFilePath: String?
    @Entry var markdownOpenAnchor: ((String) -> Void)?
    @Entry var markdownArtifactMode: MarkdownArtifactMode = .source
}

/// What a fenced code block draws in place of its source.
enum MarkdownEmbed {
    case artifact(ArtifactEvent)
    case map(PlaceMap)
}

enum ViewLink: Equatable {
    case file(FileReference)
    case web(URL)
}

struct MarkdownDocumentLink {
    var reference: FileReference
    var label: String
}

enum DocumentFileResolver {
    static func anchor(for heading: String) -> String {
        let plain = (try? AttributedString(markdown: heading)).map { String($0.characters) } ?? heading
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-_"))
        return plain.lowercased().unicodeScalars.filter { allowed.contains($0) }
            .map(String.init).joined().split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    static func isArtifactLanguage(_ language: String?) -> Bool {
        fenceInfo(language).language == "jaz-artifact"
    }

    /// What a fenced code block embeds, or nil when it is ordinary code or
    /// its body is incomplete, so it stays a code block.
    static func embed(language: String?, code: String) -> MarkdownEmbed? {
        switch fenceInfo(language).language {
        case "jaz-artifact":
            return artifact(language: language, code: code).map(MarkdownEmbed.artifact)
        case "jaz-map":
            return (try? JSONDecoder().decode(PlaceMap.self, from: Data(code.utf8))).map(MarkdownEmbed.map)
        default:
            return nil
        }
    }

    static func artifact(language: String?, code: String) -> ArtifactEvent? {
        let info = fenceInfo(language)
        guard info.language == "jaz-artifact" else { return nil }
        let trimmedCode = code.trimmed
        guard !trimmedCode.isEmpty else { return nil }
        let title = info.title.isEmpty ? "Interactive widget" : info.title
        let artifactType = trimmedCode.lowercased().hasPrefix("<svg") ? "svg" : "html"
        return ArtifactEvent(title: title, widgetCode: code, artifactType: artifactType)
    }

    /// A fence's info string as its lowercased language word and the title
    /// after it.
    private static func fenceInfo(_ infoString: String?) -> (language: String, title: String) {
        let parts = (infoString ?? "").trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        return (parts.first?.lowercased() ?? "", parts.count > 1 ? String(parts[1]).trimmed : "")
    }

    nonisolated enum Format: String {
        case markdown, html, svg, image, pdf, word, spreadsheet, presentation, source

        var isMarkup: Bool { self == .html || self == .svg }
        var hasPages: Bool { self == .pdf || self == .presentation }
        var readsOwnBytes: Bool { hasPages || self == .image || self == .word || self == .spreadsheet }
    }

    nonisolated static let spreadsheetExtensions = ["csv", "tsv", "xlsx", "xls", "xlsm", "xlsb", "ods"]

    nonisolated static func format(_ path: String) -> Format {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "htm", "html": return .html
        case "svg": return .svg
        case "pdf": return .pdf
        case "pptx": return .presentation
        case "docx": return .word
        default:
            if TranscriptImageKind.hasImageExtension(path) { return .image }
            return spreadsheetExtensions.contains(ext) ? .spreadsheet : .source
        }
    }

    nonisolated static func isPDF(_ path: String) -> Bool {
        format(path) == .pdf
    }

    private static let allowedArtifactWebSchemes: Set<String> = ["http", "https", "mailto", "jaz"]

    /// A link an embedded artifact asked to open: a file beside the document,
    /// or an allowlisted web/app URL (never `javascript:` or `data:`).
    static func artifactLink(_ href: String, relativeTo document: String?) -> ViewLink? {
        switch viewLink(href, relativeTo: document) {
        case let .file(reference):
            return .file(reference)
        case let .web(url):
            guard let scheme = url.scheme?.lowercased(), allowedArtifactWebSchemes.contains(scheme) else {
                return nil
            }
            return .web(url)
        case nil:
            return nil
        }
    }

    /// A link a plugin's view asked to open, as desktop's `resolveFileLink`
    /// reads it: a file beside the view's data, or an address on the web.
    /// Nil for a link that is neither, such as one within the page.
    static func viewLink(_ href: String, relativeTo document: String?) -> ViewLink? {
        let href = href.trimmed
        if let scheme = href.wholeMatch(of: /([A-Za-z][A-Za-z0-9+.-]*):.*/)?.1.lowercased(), scheme != "file" {
            return URL(string: href).map(ViewLink.web)
        }
        guard !href.hasPrefix("#"), let url = URL(string: href),
              let reference = FileReferenceParser.reference(from: url, requireAbsolute: false)
        else { return nil }
        if FileReferenceParser.isAbsoluteFilePath(reference.path) {
            return .file(reference)
        }
        guard let document, reference.line != nil || !(reference.path as NSString).pathExtension.isEmpty else { return nil }
        return .file(resolve(reference, relativeTo: document))
    }

    static func resolve(_ reference: FileReference, relativeTo document: String) -> FileReference {
        guard !FileReferenceParser.isAbsoluteFilePath(reference.path) else { return reference }
        let folder = (document as NSString).deletingLastPathComponent
        let path = (folder as NSString).appendingPathComponent(reference.path)
        var resolved = reference
        resolved.path = (path as NSString).standardizingPath
        return resolved
    }

    static func reference(from url: URL, relativeTo document: String?) -> FileReference? {
        if let reference = FileReferenceParser.reference(from: url) {
            return reference
        }
        guard url.scheme == nil, url.host == nil,
              !url.path.isEmpty,
              let reference = FileReferenceParser.reference(from: url, requireAbsolute: false)
        else { return nil }
        if let document {
            return resolve(reference, relativeTo: document)
        }
        return (reference.path as NSString).pathExtension.isEmpty ? nil : reference
    }

    /// A paragraph holding only a link or path to a Markdown file becomes a document card.
    static func documentLink(in prose: String) -> MarkdownDocumentLink? {
        // Runs for every paragraph on every render, so reject before parsing.
        guard format(prose.trimmingCharacters(in: CharacterSet(charactersIn: ")>"))) == .markdown,
              !prose.contains(where: \.isNewline)
        else { return nil }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: prose, options: options),
              let first = parsed.runs.first,
              parsed.runs.allSatisfy({ $0.link == first.link })
        else { return nil }
        let text = String(parsed.characters)
        let isLink = first.link != nil
        guard isLink ? !text.hasPrefix("@") && !text.hasPrefix("$") : parsed.runs.count == 1 && first.inlinePresentationIntent == nil,
              let url = first.link ?? URL(string: text),
              let reference = reference(from: url, relativeTo: nil),
              reference.line == nil,
              format(reference.path) == .markdown
        else { return nil }
        let isSentence = !FileReferenceParser.isAbsoluteFilePath(reference.path)
            && reference.path.split(separator: "/").first?.contains(where: \.isWhitespace) == true
        if !isLink && isSentence {
            return nil
        }
        return MarkdownDocumentLink(reference: reference, label: isLink ? text : "")
    }

    /// Embedded artifacts stay in the reader; a transcript preview must not start web views.
    static func documentPreview(_ content: String) -> String {
        let preview = String(content.prefix(3000))
        var lineStart = preview.startIndex
        var fences = MarkdownFenceTracker()

        while lineStart < preview.endIndex {
            let lineEnd = preview[lineStart...].firstIndex(where: \.isNewline) ?? preview.endIndex
            let line = String(preview[lineStart..<lineEnd])
            if case let .opened(fence) = fences.advance(line: line), isArtifactLanguage(fence.infoString) {
                return String(preview[..<lineStart])
            }
            guard lineEnd < preview.endIndex else { break }
            lineStart = preview.index(after: lineEnd)
        }

        return preview
    }
}
