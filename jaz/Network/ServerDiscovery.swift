import CryptoKit
import Foundation
import Security

enum ServerMode: String, Codable, Hashable, Sendable {
    case cloud
    case local
}

enum ServerAuthMethod: String, Codable, Hashable, Sendable {
    case oidc
    case bearer
    case none
}

enum OIDCAuthError: LocalizedError, Equatable {
    case invalidLoginURL(String)
    case invalidCallback
    case stateMismatch
    case stateGenerationFailed
    case missingToken
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case let .invalidLoginURL(value):
            "Invalid sign-in URL: \(value)"
        case .invalidCallback:
            "Sign-in returned an unexpected callback."
        case .stateMismatch:
            "Sign-in state could not be verified. Please try again."
        case .stateGenerationFailed:
            "Could not start a secure sign-in session."
        case .missingToken:
            "Sign-in completed without an access token."
        case let .serverError(message):
            message
        }
    }
}

enum OIDCCallbackCredential: Equatable, Sendable {
    case code(String)
    case token(String)
}

struct AuthExchangeRequest: Encodable, Sendable {
    var code: String
    var codeVerifier: String?

    enum CodingKeys: String, CodingKey {
        case code
        case codeVerifier = "code_verifier"
    }
}

struct AuthRefreshRequest: Encodable, Sendable {
    var refreshToken: String

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

struct AuthLogoutRequest: Encodable, Sendable {
    var refreshToken: String

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

nonisolated struct AuthResourceTicket: Codable, Equatable, Sendable {
    var token: String
    var expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case token
        case expiresAt = "expires_at"
    }

    init(token: String, expiresAt: String? = nil) {
        self.token = token
        self.expiresAt = expiresAt
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let rawToken = try? single.decode(String.self) {
            self.token = rawToken
            self.expiresAt = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.token = try container.decode(String.self, forKey: .token)
        self.expiresAt = try container.decodeIfPresent(String.self, forKey: .expiresAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encodeIfPresent(expiresAt, forKey: .expiresAt)
    }

    func isFresh(now: Date = .now, marginSeconds: TimeInterval = 60) -> Bool {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let expiresAt, let date = ISODate.parse(expiresAt) else { return true }
        return date.timeIntervalSince(now) > marginSeconds
    }
}

nonisolated struct CloudProfile: Codable, Equatable, Sendable {
    var userID: String?
    var orgID: String?
    var orgName: String?
    var email: String?
    var displayName: String?
    var role: String?
    var resourceTicket: AuthResourceTicket?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case orgID = "org_id"
        case orgName = "org_name"
        case email
        case displayName = "display_name"
        case role
        case resourceTicket = "resource_ticket"
    }

    var preferredOrgName: String? {
        let trimmed = orgName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var preferredDisplayName: String? {
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        let mail = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return mail.isEmpty ? nil : mail
    }
}

struct AuthExchangeUser: Decodable, Equatable, Sendable {
    var id: String?
    var userID: String?
    var orgID: String?
    var orgName: String?
    var email: String?
    var displayName: String?
    var name: String?
    var role: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case orgID = "org_id"
        case orgName = "org_name"
        case email
        case displayName = "display_name"
        case name
        case role
    }

    func cloudProfile(resourceTicket: AuthResourceTicket? = nil) -> CloudProfile {
        CloudProfile(
            userID: (userID ?? id)?.trimmed.nilIfEmpty,
            orgID: orgID?.trimmed.nilIfEmpty,
            orgName: orgName?.trimmed.nilIfEmpty,
            email: email?.trimmed.nilIfEmpty,
            displayName: (displayName ?? name)?.trimmed.nilIfEmpty,
            role: role?.trimmed.nilIfEmpty,
            resourceTicket: resourceTicket
        )
    }
}

struct AuthExchangeResponse: Decodable, Equatable, Sendable {
    var token: String
    var expiresAt: String?
    var refreshToken: String?
    var refreshExpiresAt: String?
    var user: AuthExchangeUser?
    var resourceTicket: AuthResourceTicket?

    enum CodingKeys: String, CodingKey {
        case token
        case expiresAt = "expires_at"
        case refreshToken = "refresh_token"
        case refreshExpiresAt = "refresh_expires_at"
        case user
        case resourceTicket = "resource_ticket"
    }
}

struct ServerDiscovery: Decodable, Equatable, Sendable {
    static let oidcCallbackScheme = "jaz"
    static let oidcCallbackHost = "auth"
    static let oidcCallbackPath = "/callback"
    static let oidcCallbackURL = "jaz://auth/callback"
    static let defaultOIDCLoginPath = "/v1/auth/login"

    var ok: Bool
    var mode: ServerMode
    var auth: ServerAuthMethod
    var oidcLoginURL: String?
    var oidcIssuer: String?
    var publicURL: String?
    var capabilities: HealthResponse.Capabilities?

    enum CodingKeys: String, CodingKey {
        case ok
        case mode
        case auth
        case oidcLoginURL = "oidc_login_url"
        case oidcIssuer = "oidc_issuer"
        case publicURL = "public_url"
        case capabilities
    }

    init(
        ok: Bool, mode: ServerMode, auth: ServerAuthMethod, oidcLoginURL: String? = nil,
        oidcIssuer: String? = nil, publicURL: String? = nil, capabilities: HealthResponse.Capabilities? = nil
    ) {
        self.ok = ok
        self.mode = mode
        self.auth = auth
        self.oidcLoginURL = oidcLoginURL
        self.oidcIssuer = oidcIssuer
        self.publicURL = publicURL
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decode(ServerMode.self, forKey: .mode)
        ok = try values.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        if mode == .cloud {
            auth = try values.decodeIfPresent(ServerAuthMethod.self, forKey: .auth) ?? .oidc
        } else {
            auth = try values.decode(ServerAuthMethod.self, forKey: .auth)
        }
        oidcLoginURL = try values.decodeIfPresent(String.self, forKey: .oidcLoginURL)
        oidcIssuer = try values.decodeIfPresent(String.self, forKey: .oidcIssuer)
        publicURL = try values.decodeIfPresent(String.self, forKey: .publicURL)
        capabilities = try values.decodeIfPresent(HealthResponse.Capabilities.self, forKey: .capabilities)
    }

    static func fetch(from baseURL: String, token: String = "", session: URLSession? = nil) async throws -> ServerDiscovery {
        let client = APIClient(baseURL: baseURL, token: token, session: session, timeoutSeconds: 10)
        do {
            let discovery: ServerDiscovery = try await client.get("/.well-known/jaz-server")
            guard discovery.ok else {
                throw APIError.http(status: 503, message: "Server at \(client.baseURL) is unhealthy")
            }
            return discovery
        } catch let error as APIError {
            let shouldFallback: Bool
            switch error {
            case .http(status: 404, _), .decoding:
                shouldFallback = true
            default:
                shouldFallback = false
            }
            guard shouldFallback else {
                throw error
            }
            return try await fetchLegacyHealth(client: client)
        } catch is DecodingError {
            return try await fetchLegacyHealth(client: client)
        }
    }

    static func generateOIDCState() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw OIDCAuthError.stateGenerationFailed
        }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func pkceS256Challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func oidcStartURL(
        baseURL: String,
        state: String,
        codeChallenge: String? = nil,
        callbackURL: String = Self.oidcCallbackURL
    ) throws -> URL {
        let trimmedState = state.trimmed
        guard !trimmedState.isEmpty else {
            throw OIDCAuthError.stateMismatch
        }
        let origin = BackendSettings.normalizeBaseURL(baseURL)
        guard BackendSettings.isSecureConnection(origin),
              let originComponents = URLComponents(string: origin),
              let originScheme = originComponents.scheme?.lowercased(),
              let originHost = originComponents.host?.lowercased(),
              !originHost.isEmpty,
              originComponents.user == nil,
              originComponents.password == nil
        else {
            throw OIDCAuthError.invalidLoginURL(baseURL)
        }
        let originPort = Self.normalizedPort(scheme: originScheme, port: originComponents.port)

        let rawPath = oidcLoginURL?.trimmed ?? ""
        let path = rawPath.isEmpty ? Self.defaultOIDCLoginPath : rawPath
        let target: String
        if path.hasPrefix("/") {
            guard !path.hasPrefix("//"),
                  !path.hasPrefix("/\\"),
                  !Self.pathPrefixBeforeQuery(path).contains("\\")
            else {
                throw OIDCAuthError.invalidLoginURL(path)
            }
            target = origin + path
        } else if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            guard BackendSettings.isSecureConnection(path),
                  !Self.pathPrefixBeforeQuery(path).contains("\\")
            else {
                throw OIDCAuthError.invalidLoginURL(path)
            }
            target = path
        } else {
            throw OIDCAuthError.invalidLoginURL(path)
        }

        guard var components = URLComponents(string: target),
              Self.matchesOrigin(
                  components,
                  scheme: originScheme,
                  host: originHost,
                  normalizedPort: originPort
              )
        else {
            throw OIDCAuthError.invalidLoginURL(path)
        }

        var queryItems = (components.queryItems ?? []).filter {
            $0.name != "client_redirect" && $0.name != "state" && $0.name != "code_challenge"
        }
        queryItems.append(URLQueryItem(name: "client_redirect", value: callbackURL))
        queryItems.append(URLQueryItem(name: "state", value: trimmedState))
        if let challenge = codeChallenge?.trimmed, !challenge.isEmpty {
            queryItems.append(URLQueryItem(name: "code_challenge", value: challenge))
        }
        components.queryItems = queryItems
        guard let url = components.url,
              let finalComponents = URLComponents(url: url, resolvingAgainstBaseURL: false),
              Self.matchesOrigin(
                  finalComponents,
                  scheme: originScheme,
                  host: originHost,
                  normalizedPort: originPort
              )
        else {
            throw OIDCAuthError.invalidLoginURL(target)
        }
        return url
    }

    static func extractOIDCCredential(from callbackURL: URL, expectedState: String) throws -> OIDCCallbackCredential {
        guard callbackURL.scheme?.lowercased() == oidcCallbackScheme,
              let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == oidcCallbackHost,
              components.path == oidcCallbackPath,
              components.user == nil,
              components.password == nil,
              components.port == nil
        else {
            throw OIDCAuthError.invalidCallback
        }

        let queryItems = components.queryItems ?? []
        if value(named: "token", in: queryItems) != nil || value(named: "code", in: queryItems) != nil {
            throw OIDCAuthError.invalidCallback
        }

        let fragmentItems = parseQueryItems(fromFragment: components.percentEncodedFragment)
        let expected = expectedState.trimmed
        let fragmentState = value(named: "state", in: fragmentItems)
        let code = value(named: "code", in: fragmentItems)
        let token = value(named: "token", in: fragmentItems)

        if code != nil || token != nil {
            guard !expected.isEmpty,
                  let actualState = fragmentState,
                  constantTimeEquals(actualState, expected)
            else {
                throw OIDCAuthError.stateMismatch
            }
            if let code {
                return .code(code)
            }
            if let token {
                return .token(token)
            }
        }

        if let actualState = fragmentState,
           !expected.isEmpty,
           !constantTimeEquals(actualState, expected) {
            throw OIDCAuthError.stateMismatch
        }

        if let message = value(named: "error_description", in: fragmentItems)
            ?? value(named: "error", in: fragmentItems)
            ?? value(named: "error_description", in: queryItems)
            ?? value(named: "error", in: queryItems) {
            throw OIDCAuthError.serverError(message.replacingOccurrences(of: "+", with: " "))
        }
        throw OIDCAuthError.missingToken
    }

    static func exchangeOIDCCode(
        _ code: String,
        at baseURL: String,
        codeVerifier: String? = nil,
        session: URLSession? = nil
    ) async throws -> AuthExchangeResponse {
        let trimmedCode = code.trimmed
        guard !trimmedCode.isEmpty else {
            throw OIDCAuthError.missingToken
        }
        let client = APIClient(baseURL: baseURL, token: "", session: session, timeoutSeconds: 10)
        let verifier = codeVerifier?.trimmed
        let response: AuthExchangeResponse = try await client.post(
            "/v1/auth/exchange",
            body: AuthExchangeRequest(
                code: trimmedCode,
                codeVerifier: verifier?.isEmpty == false ? verifier : nil
            )
        )
        guard !response.token.trimmed.isEmpty else {
            throw OIDCAuthError.missingToken
        }
        return response
    }

    static func refreshCloudSession(
        refreshToken: String,
        at baseURL: String,
        session: URLSession? = nil
    ) async throws -> AuthExchangeResponse {
        let trimmedRefresh = refreshToken.trimmed
        guard !trimmedRefresh.isEmpty else {
            throw OIDCAuthError.missingToken
        }
        let client = APIClient(baseURL: baseURL, token: "", session: session, timeoutSeconds: 10)
        let response: AuthExchangeResponse = try await client.post(
            "/v1/auth/refresh",
            body: AuthRefreshRequest(refreshToken: trimmedRefresh)
        )
        guard !response.token.trimmed.isEmpty else {
            throw OIDCAuthError.missingToken
        }
        return response
    }

    static func jwtExpirationDate(for token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[1].isEmpty else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 {
            payload.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? TimeInterval,
              exp.isFinite, exp > 0
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    static func isTokenNearExpiry(_ token: String, now: Date = .now, leewaySeconds: TimeInterval = 300) -> Bool {
        guard let expiration = jwtExpirationDate(for: token) else { return false }
        return expiration.timeIntervalSince(now) <= leewaySeconds
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsBytes = Array(lhs.utf8)
        let rhsBytes = Array(rhs.utf8)
        var diff = lhsBytes.count ^ rhsBytes.count
        let length = max(lhsBytes.count, rhsBytes.count)
        for index in 0..<length {
            let left = index < lhsBytes.count ? lhsBytes[index] : 0
            let right = index < rhsBytes.count ? rhsBytes[index] : 0
            diff |= Int(left ^ right)
        }
        return diff == 0
    }

    private static func fetchLegacyHealth(client: APIClient) async throws -> ServerDiscovery {
        let health: HealthResponse = try await client.get("/health")
        guard health.ok else {
            throw APIError.http(status: 503, message: "Server at \(client.baseURL) is unhealthy")
        }
        return ServerDiscovery(
            ok: true,
            mode: .local,
            auth: health.authRequired == false ? .none : .bearer,
            oidcLoginURL: nil,
            oidcIssuer: nil,
            publicURL: nil,
            capabilities: health.capabilities
        )
    }

    private static func matchesOrigin(
        _ components: URLComponents,
        scheme: String,
        host: String,
        normalizedPort: Int?
    ) -> Bool {
        guard components.user == nil,
              components.password == nil,
              let candidateScheme = components.scheme?.lowercased(),
              let candidateHost = components.host?.lowercased(),
              candidateScheme == scheme,
              candidateHost == host
        else {
            return false
        }
        return Self.normalizedPort(scheme: candidateScheme, port: components.port) == normalizedPort
    }

    private static func normalizedPort(scheme: String, port: Int?) -> Int? {
        if scheme == "https", port == 443 {
            return nil
        }
        if scheme == "http", port == 80 {
            return nil
        }
        return port
    }

    private static func pathPrefixBeforeQuery(_ raw: String) -> String {
        if let end = raw.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            return String(raw[..<end])
        }
        return raw
    }

    private static func parseQueryItems(fromFragment rawFragment: String?) -> [URLQueryItem] {
        guard var fragment = rawFragment?.trimmed, !fragment.isEmpty else {
            return []
        }
        if fragment.hasPrefix("/") {
            if let queryStart = fragment.firstIndex(of: "?") {
                fragment = String(fragment[fragment.index(after: queryStart)...])
            }
        } else if fragment.hasPrefix("#") || fragment.hasPrefix("?") {
            fragment.removeFirst()
        }
        var components = URLComponents()
        components.percentEncodedQuery = fragment
        return components.queryItems ?? []
    }

    private static func value(named name: String, in items: [URLQueryItem]) -> String? {
        let value = items.first { $0.name == name }?.value?.trimmed
        return value?.isEmpty == false ? value : nil
    }
}
