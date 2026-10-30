import SwiftUI

extension EnvironmentValues {
    @Entry var markdownFilePath: String?
    @Entry var markdownOpenAnchor: ((String) -> Void)?
}

enum DocumentFileResolver {
    static func anchor(for heading: String) -> String {
        let plain = (try? AttributedString(markdown: heading)).map { String($0.characters) } ?? heading
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-_"))
        return plain.lowercased().unicodeScalars.filter { allowed.contains($0) }
            .map(String.init).joined().split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    static func artifact(language: String?, code: String) -> ArtifactEvent? {
        let parts = (language ?? "").split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.first == "jaz-artifact" else { return nil }
        let title = parts.count > 1 ? String(parts[1]) : "Visualisation"
        return ArtifactEvent(title: title, widgetCode: code)
    }

    static func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown", "mdown", "mkd"].contains((path as NSString).pathExtension.lowercased())
    }

    static func resolve(_ reference: FileReference, relativeTo document: String) -> FileReference {
        guard !FileReferenceParser.isAbsoluteFilePath(reference.path) else { return reference }
        let folder = (document as NSString).deletingLastPathComponent
        let path = (folder as NSString).appendingPathComponent(reference.path)
        return FileReference(path: (path as NSString).standardizingPath, line: reference.line)
    }

    static func reference(from url: URL, relativeTo document: String?) -> FileReference? {
        if let reference = FileReferenceParser.reference(from: url) {
            return reference
        }
        guard let document, url.scheme == nil, url.host == nil,
              !url.path.isEmpty,
              let reference = FileReferenceParser.parseLoose(url.path)
        else { return nil }
        return resolve(reference, relativeTo: document)
    }
}
