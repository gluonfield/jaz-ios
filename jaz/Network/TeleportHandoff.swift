import CryptoKit
import Foundation
import Security

nonisolated struct TeleportHandoff {
    let origin: URL
    let verifier: String
    let state: String

    init(origin: URL) throws {
        try self.init(origin: origin, verifier: Self.randomToken(), state: Self.randomToken())
    }

    init(origin: URL, verifier: String, state: String) throws {
        guard origin.scheme == "https", origin.host?.isEmpty == false,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.path == "/" else { throw Failure.invalidOrigin }
        self.origin = origin
        self.verifier = verifier
        self.state = state
    }

    static func challenge(for verifier: String) -> String {
        encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    var authorizationURL: URL {
        origin.appendingPathComponent("_jaz/teleport/authorize").appending(queryItems: [
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier))
        ])
    }

    func code(from callback: URL) throws -> String {
        guard callback.scheme == "jaz", callback.host == "teleport", callback.path == "/callback",
              callback.user == nil, callback.password == nil, callback.port == nil, callback.fragment == nil,
              let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems,
              query.filter({ $0.name == "state" }).count == 1,
              query.first(where: { $0.name == "state" })?.value == state,
              query.filter({ $0.name == "code" }).count == 1,
              let code = query.first(where: { $0.name == "code" })?.value, Self.isToken(code)
        else { throw Failure.invalidCallback }
        return code
    }

    func checkSupport(using session: URLSession) async throws {
        let data = try await send(URLRequest(url: origin.appendingPathComponent(".well-known/jaz-teleport-auth")), using: session)
        struct Discovery: Decodable { let version: Int }
        guard let discovery = try? JSONDecoder().decode(Discovery.self, from: data), discovery.version == 1 else {
            throw Failure.unsupportedServer
        }
    }

    func redeem(_ callback: URL, using session: URLSession) async throws -> [HTTPCookie] {
        var request = URLRequest(url: origin.appendingPathComponent("_jaz/teleport/token"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code(from: callback), "code_verifier": verifier])
        let data = try await send(request, using: session)
        let values = try JSONDecoder().decode([String: String].self, from: data)
        let cookies = values.compactMap { name, value -> HTTPCookie? in
            guard ["__Host-grv_app_session", "__Host-grv_app_session_subject"].contains(name), !value.isEmpty,
                  let host = origin.host else { return nil }
            return HTTPCookie(properties: [.name: name, .value: value, .domain: host, .path: "/", .secure: "TRUE"])
        }
        guard cookies.contains(where: { $0.name == "__Host-grv_app_session" }) else { throw Failure.invalidSession }
        var health = URLRequest(url: origin.appendingPathComponent("health"))
        health.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies)
        let healthData = try await send(health, using: session)
        struct Health: Decodable { let ok: Bool }
        guard (try? JSONDecoder().decode(Health.self, from: healthData))?.ok == true else { throw Failure.invalidSession }
        return cookies
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
    }

    private func send(_ request: URLRequest, using session: URLSession) async throws -> Data {
        var request = request
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if request.url?.path == "/.well-known/jaz-teleport-auth" { throw Failure.unsupportedServer }
            throw Failure.invalidSession
        }
        return data
    }

    private static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Failure.cannotStart
        }
        return encode(Data(bytes))
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func isToken(_ value: String) -> Bool {
        guard value.utf8.count == 43,
              let bytes = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=")
        else { return false }
        return bytes.count == 32 && encode(bytes) == value
    }

    enum Failure: LocalizedError {
        case invalidOrigin, unsupportedServer, invalidCallback, invalidSession, cannotStart

        var errorDescription: String? {
            switch self {
            case .invalidOrigin: "Secure browser sign-in requires an HTTPS server address."
            case .unsupportedServer: "This server does not support secure browser sign-in for the Jaz app yet. Ask your administrator to enable it."
            case .invalidCallback: "The browser returned an unexpected sign-in response. Please try again."
            case .invalidSession: "The Teleport session could not be verified. Please sign in again."
            case .cannotStart: "The sign-in browser could not be opened. Please try again."
            }
        }
    }
}
