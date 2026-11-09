import CryptoKit
import Foundation

nonisolated struct TeleportDirectLogin {
    let origin: URL
    let proxy: URL

    static func discover(origin: URL, session: URLSession) async throws -> Self {
        guard origin.scheme == "https", origin.user == nil, origin.password == nil,
              origin.host != nil else { throw Failure.invalidResponse }
        let (_, response) = try await session.data(for: URLRequest(url: origin.appendingPathComponent("health")))
        guard let response = response as? HTTPURLResponse,
              let launch = TeleportTransport.loginURL(in: response),
              var components = URLComponents(url: launch, resolvingAgainstBaseURL: false)
        else { throw Failure.invalidResponse }
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let proxy = components.url else { throw Failure.invalidResponse }
        return Self(origin: origin, proxy: proxy)
    }

    func begin(user: String, password: String, callback: URL, session: URLSession) async throws -> URL {
        let data = try await post("mfa/login/begin", body: [
            "user": user, "pass": password, "browser_mfa_tsh_redirect_url": callback.absoluteString
        ], session: session)
        struct Challenge: Decodable {
            struct Browser: Decodable { let requestId: String }
            let browser_challenge: Browser?
        }
        guard let challenge = try JSONDecoder().decode(Challenge.self, from: data).browser_challenge,
              UUID(uuidString: challenge.requestId) != nil else { throw Failure.browserUnavailable }
        return proxy.appendingPathComponent("web/mfa/browser/" + challenge.requestId)
    }

    func finish(user: String, assertion: Data, session: URLSession) async throws -> [HTTPCookie] {
        let object = try JSONSerialization.jsonObject(with: assertion)
        let login = try await post("mfa/login/finishsession", body: [
            "user": user, "webauthnAssertionResponse": object
        ], session: session)
        struct Login: Decodable { let token: String }
        let token = try JSONDecoder().decode(Login.self, from: login).token
        guard !token.isEmpty else { throw Failure.invalidResponse }
        let result = try await post("sessions/app", body: ["fqdn": origin.host!], token: token, session: session)
        struct AppSession: Decodable {
            let cookie_value: String
            let subject_cookie_value: String?
            let fqdn: String
        }
        let app = try JSONDecoder().decode(AppSession.self, from: result)
        guard app.fqdn.lowercased() == origin.host?.lowercased(), !app.cookie_value.isEmpty else {
            throw Failure.invalidResponse
        }
        var values = ["__Host-grv_app_session": app.cookie_value]
        if let subject = app.subject_cookie_value, !subject.isEmpty {
            values["__Host-grv_app_session_subject"] = subject
        }
        let cookies = values.compactMap { name, value in
            HTTPCookie(properties: [.name: name, .value: value, .domain: app.fqdn, .path: "/", .secure: "TRUE"])
        }
        var health = URLRequest(url: origin.appendingPathComponent("health"))
        health.httpShouldHandleCookies = false
        health.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies)
        let (data, response) = try await session.data(for: health)
        struct Health: Decodable { let ok: Bool }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              (try? JSONDecoder().decode(Health.self, from: data))?.ok == true else {
            throw Failure.healthFailed
        }
        return cookies
    }

    private func post(_ path: String, body: [String: Any], token: String? = nil, session: URLSession) async throws -> Data {
        var request = URLRequest(url: proxy.appendingPathComponent("webapi/" + path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard response.statusCode == 200 else {
            throw Failure.rejected(path: path, status: response.statusCode)
        }
        return data
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
    }

    enum Failure: LocalizedError {
        case cannotStart, invalidResponse, browserUnavailable, healthFailed, rejected(path: String, status: Int)
        var errorDescription: String? {
            switch self {
            case .cannotStart: "The sign-in browser could not be opened. Please try again."
            case .invalidResponse: "Teleport returned an unexpected response."
            case .browserUnavailable: "This Teleport account did not offer Browser MFA."
            case .healthFailed: "Teleport signed in, but the application session could not be verified."
            case let .rejected(path, status): "Teleport rejected \(path) (HTTP \(status))."
            }
        }
    }
}

nonisolated struct TeleportBrowserEnvelope {
    let key: SymmetricKey
    init() { key = SymmetricKey(size: .bits256) }
    init(key: SymmetricKey) { self.key = key }
    var secret: String { key.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() } }

    func assertion(from response: String) throws -> Data {
        struct Envelope: Decodable { let ciphertext: Data; let nonce: Data }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(response.utf8))
        guard envelope.nonce.count == 12, envelope.ciphertext.count >= 16 else {
            throw TeleportDirectLogin.Failure.invalidResponse
        }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: envelope.nonce),
                                      ciphertext: envelope.ciphertext.dropLast(16),
                                      tag: envelope.ciphertext.suffix(16))
        let plaintext = try AES.GCM.open(box, using: key)
        guard let payload = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
              let assertion = payload["browser_mfa_webauthn_response"] as? [String: Any] else {
            throw TeleportDirectLogin.Failure.invalidResponse
        }
        return try JSONSerialization.data(withJSONObject: assertion)
    }
}
