import Foundation

struct PreviewProxyRequest: Encodable {
    var url: String
}

struct PreviewProxyResponse: Decodable {
    var url: String
}

enum PreviewProxyError: LocalizedError {
    case unreachable

    var errorDescription: String? {
        "Remote preview is unreachable. Check the server preview URL template and its DNS, TLS, and reverse-proxy routing."
    }
}

enum PreviewProxy {
    static func requiresRegistration(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "0.0.0.0" || host == "::1" {
            return true
        }
        let octets = host.split(separator: ".")
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    static func verifiedURL(from proxy: PreviewProxyResponse) async throws -> URL {
        guard let source = URL(string: proxy.url) else { throw PreviewProxyError.unreachable }
        guard let sourceScheme = source.scheme,
              ["http", "https"].contains(sourceScheme)
        else { throw PreviewProxyError.unreachable }
        if requiresRegistration(source) { return source }

        guard var components = URLComponents(url: source, resolvingAgainstBaseURL: false) else {
            throw PreviewProxyError.unreachable
        }
        components.path = "/.well-known/jaz-preview"
        components.query = nil
        components.fragment = nil
        guard let probe = components.url else { throw PreviewProxyError.unreachable }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: probe)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch {
            throw PreviewProxyError.unreachable
        }
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 204,
              http.url == probe,
              http.value(forHTTPHeaderField: "X-Jaz-Preview") == "ready"
        else { throw PreviewProxyError.unreachable }
        return source
    }
}
