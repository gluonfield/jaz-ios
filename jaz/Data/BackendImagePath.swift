import Foundation

/// Only file-serving routes may receive credentials on behalf of a Markdown
/// or projected image. Preserve the encoded path and query for the request.
nonisolated struct BackendImagePath {
    let value: String

    static func relativePath(for url: URL, baseURL: String) -> String? {
        if url.scheme == nil, url.host == nil {
            return String(url.absoluteString.prefix { $0 != "#" })
        }
        return APIClient.sameOriginPath(for: url, baseURL: baseURL)
    }

    init?(_ relativePath: String) {
        guard let address = URLComponents(string: relativePath),
              address.scheme == nil, address.host == nil,
              let path = address.percentEncodedPath.removingPercentEncoding,
              !path.contains("\\"), !path.contains("\0"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }

        if path.wholeMatch(of: #/\/v1/sessions/[^/]+/file/#) != nil {
            // Local returns JSON metadata unless the request asks for file bytes.
            var components = address
            var query = (address.percentEncodedQueryItems ?? []).filter { $0.name != "raw" }
            query.append(URLQueryItem(name: "raw", value: "1"))
            components.percentEncodedQueryItems = query
            guard let rawPath = components.string else { return nil }
            value = rawPath
            return
        }
        guard path == "/v1/org/icon"
            || path.wholeMatch(of: #/\/v1/sessions/[^/]+/(attachments/[^/]+|assets/.+)/#) != nil
            || path.wholeMatch(of: #/\/v1/runs/[^/]+/files/.+/#) != nil
            || path.wholeMatch(of: #/\/v1/(spaces/[^/]+|bots/[^/]+/project)/files/content/#) != nil
        else { return nil }
        value = relativePath
    }
}
