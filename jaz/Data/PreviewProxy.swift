import Foundation

struct PreviewProxyRequest: Encodable {
    var url: String
}

struct PreviewProxyResponse: Decodable {
    var url: String
    var probeURL: String?

    enum CodingKeys: String, CodingKey {
        case url
        case probeURL = "probe_url"
    }
}

enum PreviewProxyError: LocalizedError {
    case missingProbe
    case unreachable

    var errorDescription: String? {
        switch self {
        case .missingProbe:
            "This Jaz backend cannot verify remote preview routing. Update the backend and configure its preview URL template."
        case .unreachable:
            "Remote preview is unreachable. Check the server preview URL template and its DNS, TLS, and reverse-proxy routing."
        }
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
        guard let source = URL(string: proxy.url),
              let rawProbe = proxy.probeURL
        else { throw PreviewProxyError.missingProbe }
        guard let sourceScheme = source.scheme,
              ["http", "https"].contains(sourceScheme),
              !requiresRegistration(source),
              let probe = URL(string: rawProbe),
              sourceScheme == probe.scheme,
              source.host == probe.host,
              source.port == probe.port
        else { throw PreviewProxyError.unreachable }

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
