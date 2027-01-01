import Foundation

nonisolated struct ProjectedImage: Codable, Hashable, Sendable {
    var url: String?
    var mediaType: String?
    var base64: String?
    var detail: String?
    var path: String?
    var omittedBase64: Bool?
    var base64Bytes: Int?

    enum CodingKeys: String, CodingKey {
        case url
        case mediaType = "media_type"
        case base64
        case detail
        case path
        case omittedBase64 = "omitted_base64"
        case base64Bytes = "base64_bytes"
    }

    var displayName: String {
        if let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return (path as NSString).lastPathComponent
        }
        if let url = url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = URL(string: url),
           !parsed.lastPathComponent.isEmpty,
           parsed.lastPathComponent != "/" {
            return parsed.lastPathComponent
        }
        return "Image"
    }

    func transcriptImageSource(sessionID: String?) -> TranscriptImageSource? {
        if let base64 = base64?.trimmingCharacters(in: .whitespacesAndNewlines), !base64.isEmpty {
            let mime = mediaType?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMime = (mime?.isEmpty == false ? mime : nil) ?? "image/png"
            return .dataURI("data:\(resolvedMime);base64,\(base64)")
        }
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            if rawURL.lowercased().hasPrefix("data:") {
                return .dataURI(rawURL)
            }
            if let parsed = TranscriptImageSource.imageURL(rawURL) {
                return .webImage(parsed, sessionID: sessionID)
            }
        }
        if let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            if let url = TranscriptImageSource.imageURL(path) { return .webImage(url, sessionID: sessionID) }
            if let sessionID, !sessionID.isEmpty {
                return .sessionFile(sessionID: sessionID, path: path)
            }
        }
        return nil
    }
}

nonisolated struct ProjectedCitation: Codable, Hashable, Sendable {
    static func additionalSources(_ citations: [Self], markdown: String) -> [Self] {
        guard !citations.isEmpty else { return [] }
        let parsed = try? AttributedString(markdown: markdown)
        var seen = Set(parsed?.runs.compactMap { $0.link } ?? [])
        return citations.filter { citation in
            guard let url = citation.webURL else { return false }
            return seen.insert(url).inserted
        }
    }

    var type: String?
    var url: String?
    var title: String?
    var citedText: String?

    enum CodingKeys: String, CodingKey {
        case type
        case url
        case title
        case citedText = "cited_text"
    }

    var displayLabel: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = URL(string: rawURL),
           let host = parsed.host,
           !host.isEmpty {
            return host
        }
        return url ?? "Source"
    }

    var webURL: URL? {
        guard let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = URL(string: rawURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return parsed
    }
}
