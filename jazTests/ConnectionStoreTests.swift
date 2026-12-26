import AuthenticationServices
import Security
import XCTest
@testable import jaz

@MainActor
final class ConnectionStoreTests: XCTestCase {
    private var settings: BackendSettings!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var browserAuth: MockBrowserAuthenticator!
    private var targets: [String] = []

    override func setUp() async throws {
        suiteName = "ConnectionStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = BackendSettings(defaults: defaults)
        browserAuth = MockBrowserAuthenticator()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConnectionURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        for target in targets {
            settings.setCredentials(token: nil, refreshToken: nil, for: target)
        }
        session.invalidateAndCancel()
        ConnectionURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Transport & URL Normalization

    func testWebSocketCredentialsUseHeaderAndSecureURLs() async throws {
        var checkedAccess = false
        ConnectionURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/health")
            checkedAccess = true
            return self.localVerifiedReply(request)
        }
        let task = try await APIClient(baseURL: freshTarget(), token: "sensitive-token", session: session)
            .webSocketTask("/v1/sessions/thread/terminal")
        XCTAssertTrue(checkedAccess)
        XCTAssertEqual(task.originalRequest?.url?.scheme, "wss")
        XCTAssertNil(task.originalRequest?.url?.query)
        XCTAssertEqual(task.originalRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer sensitive-token")
    }

    func testConnectionUsesHTTPSForLoopbackLookalikesAndHTTPForIPv6Loopback() async throws {
        for (input, expected) in [
            ("localhost.lookalike.invalid:5299", "https://localhost.lookalike.invalid:5299"),
            ("127.0.0.1.lookalike.invalid:5299", "https://127.0.0.1.lookalike.invalid:5299"),
            ("[::1]:5299", "http://[::1]:5299")
        ] {
            targets.append(expected)
            var requests: [URLRequest] = []
            ConnectionURLProtocol.handler = { request in
                if request.url!.path == "/v1/auth/logout" {
                    return (204, "")
                }
                requests.append(request)
                if request.url!.path == "/.well-known/jaz-server" {
                    return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer local-secret")
                return self.localVerifiedReply(request)
            }
            let store = makeStore()
            let error = await store.connect(rawURL: input + "#key=local-secret")
            XCTAssertNil(error)
            XCTAssertEqual(store.status, .connected)
            XCTAssertEqual(store.baseURL, expected)
            XCTAssertEqual(requests.map { $0.url!.path }, ["/.well-known/jaz-server", "/health", "/v1/auth/check"])
            XCTAssertTrue(requests.allSatisfy { $0.url!.absoluteString.hasPrefix(expected + "/") })
            await store.signOut().value
        }
    }

    func testRejectsInsecureRemoteHTTPURL() async {
        let store = makeStore()
        let error = await store.connect(rawURL: "http://remote.example.invalid")
        XCTAssertEqual(error, "Remote connections require HTTPS")
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertNil(store.repository)
    }

    // MARK: - Server Discovery & OIDC Helpers

    func testDiscoveryFallsBackToHealthWhenWellKnownReturns404() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            paths.append(request.url!.path)
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (404, #"{"error":"not found"}"#)
            case "/health":
                return (200, #"{"ok":true,"auth_required":true,"capabilities":{"session_file_read":true}}"#)
            default:
                throw URLError(.badURL)
            }
        }
        let discovery = try await ServerDiscovery.fetch(from: target, session: session)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/health"])
        XCTAssertEqual(discovery.mode, .local)
        XCTAssertEqual(discovery.auth, .bearer)
        XCTAssertEqual(discovery.capabilities?.sessionFileRead, true)
    }

    func testDiscoveryFallbackHandlesUnauthenticatedOlderLocalServer() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { request in
            if request.url!.path == "/.well-known/jaz-server" {
                return (404, "404 page not found")
            }
            return (200, #"{"ok":true,"auth_required":false}"#)
        }
        let discovery = try await ServerDiscovery.fetch(from: target, session: session)
        XCTAssertEqual(discovery.mode, .local)
        XCTAssertEqual(discovery.auth, .none)
    }

    func testDiscoveryFallsBackToHealthWhenWellKnownReturnsHTML() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            paths.append(request.url!.path)
            if request.url!.path == "/.well-known/jaz-server" {
                return (200, "<!doctype html><html><body>Jaz Web</body></html>")
            }
            return (200, #"{"ok":true,"auth_required":true}"#)
        }
        let discovery = try await ServerDiscovery.fetch(from: target, session: session)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/health"])
        XCTAssertEqual(discovery.mode, .local)
        XCTAssertEqual(discovery.auth, .bearer)
    }

    func testOIDCStartURLRequiresSameOriginOrSafeRelativePath() throws {
        let base = "https://jaz.example.invalid"
        let state = try ServerDiscovery.generateOIDCState()
        XCTAssertGreaterThanOrEqual(state.count, 43)

        let relative = ServerDiscovery(ok: true, mode: .cloud, auth: .oidc, oidcLoginURL: "/v1/auth/login")
        let relativeURL = try relative.oidcStartURL(baseURL: base, state: state)
        let relativeComponents = try XCTUnwrap(URLComponents(url: relativeURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(relativeComponents.scheme, "https")
        XCTAssertEqual(relativeComponents.host, "jaz.example.invalid")
        XCTAssertEqual(relativeComponents.path, "/v1/auth/login")
        XCTAssertEqual(relativeComponents.queryItems?.first(where: { $0.name == "client_redirect" })?.value, "jaz://auth/callback")
        XCTAssertEqual(relativeComponents.queryItems?.first(where: { $0.name == "state" })?.value, state)

        let sameOrigin = ServerDiscovery(ok: true, mode: .cloud, auth: .oidc, oidcLoginURL: "https://jaz.example.invalid:443/v1/auth/login")
        let sameOriginURL = try sameOrigin.oidcStartURL(baseURL: base, state: state)
        XCTAssertEqual(sameOriginURL.host, "jaz.example.invalid")

        for invalid in [
            "https://evil.invalid/v1/auth/login",
            "https://jaz.example.invalid:8443/v1/auth/login",
            "http://jaz.example.invalid/v1/auth/login",
            "https://jaz.example.invalid@evil.invalid/v1/auth/login",
            "//evil.invalid/v1/auth/login",
            "/\\evil.invalid/v1/auth/login",
            "v1/auth/login",
            "javascript:alert(1)"
        ] {
            let discovery = ServerDiscovery(ok: true, mode: .cloud, auth: .oidc, oidcLoginURL: invalid)
            XCTAssertThrowsError(try discovery.oidcStartURL(baseURL: base, state: state), "Expected \(invalid) to fail") { error in
                guard case .invalidLoginURL = error as? OIDCAuthError else {
                    return XCTFail("Unexpected error for \(invalid): \(error)")
                }
            }
        }
    }

    func testOIDCCallbackRequiresStrictPathStateAndFragmentOnly() throws {
        let state = "expected-state-token-123"
        XCTAssertEqual(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#code=one-time-code&state=\(state)")),
                expectedState: state
            ),
            .code("one-time-code")
        )
        XCTAssertEqual(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#token=jwt-frag&state=\(state)")),
                expectedState: state
            ),
            .token("jwt-frag")
        )
        XCTAssertEqual(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#code=preferred-code&token=ignored-token&state=\(state)")),
                expectedState: state
            ),
            .code("preferred-code")
        )
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback?token=jwt-query#state=\(state)")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .invalidCallback)
        }
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback?code=query-code#state=\(state)")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .invalidCallback)
        }
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#code=one-time-code&state=wrong-state")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .stateMismatch)
        }
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#token=jwt-frag")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .stateMismatch)
        }
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback#error=access_denied&error_description=Account+not+allowed")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .serverError("Account not allowed"))
        }
        XCTAssertThrowsError(
            try ServerDiscovery.extractOIDCCredential(
                from: try XCTUnwrap(URL(string: "jaz://auth/callback")),
                expectedState: state
            )
        ) { error in
            XCTAssertEqual(error as? OIDCAuthError, .missingToken)
        }
        for badCallback in [
            "https://evil.invalid/callback#token=nope&state=\(state)",
            "jaz://other/callback#code=abc&state=\(state)",
            "jaz://auth/other#code=abc&state=\(state)"
        ] {
            XCTAssertThrowsError(
                try ServerDiscovery.extractOIDCCredential(
                    from: try XCTUnwrap(URL(string: badCallback)),
                    expectedState: state
                )
            ) { error in
                XCTAssertEqual(error as? OIDCAuthError, .invalidCallback)
            }
        }
    }

    // MARK: - Cloud OIDC Flow

    func testCloudOIDCExchangesSingleUseCodeViaAuthExchangeAndActivatesClient() async throws {
        let target = freshTarget()
        var paths: [String] = []
        var capturedChallenge: String?
        var discoveryCalls = 0
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            if path == "/v1/auth/logout" {
                return (204, "")
            }
            paths.append(path)
            switch path {
            case "/.well-known/jaz-server":
                discoveryCalls += 1
                if discoveryCalls == 1 {
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                } else {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer exchanged-jwt-999")
                }
                return (200, """
                {
                  "ok": true,
                  "mode": "cloud",
                  "auth": "oidc",
                  "oidc_login_url": "/v1/auth/login",
                  "oidc_issuer": "https://accounts.example.invalid",
                  "public_url": "\(target)"
                }
                """)
            case "/v1/auth/exchange":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(body["code"], "single-use-code-42")
                let verifier = try XCTUnwrap(body["code_verifier"])
                XCTAssertGreaterThanOrEqual(verifier.count, 43)
                XCTAssertEqual(ServerDiscovery.pkceS256Challenge(for: verifier), capturedChallenge)
                return (200, """
                {
                  "token": "exchanged-jwt-999",
                  "user": { "id": "user-1", "email": "member@example.invalid" },
                  "resource_ticket": { "token": "ticket-1", "expires_at": "2026-12-01T00:00:00Z" }
                }
                """)
            case "/v1/auth/me":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer exchanged-jwt-999")
                return (200, #"{"ok":true,"sub":"user-1","email":"member@example.invalid"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, scheme in
            XCTAssertEqual(scheme, "jaz")
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.path, "/v1/auth/login")
            XCTAssertEqual(
                components.queryItems?.first(where: { $0.name == "client_redirect" })?.value,
                "jaz://auth/callback"
            )
            let state = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "state" })?.value)
            XCTAssertGreaterThanOrEqual(state.count, 43)
            let challenge = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "code_challenge" })?.value)
            XCTAssertGreaterThanOrEqual(challenge.count, 43)
            capturedChallenge = challenge
            return try XCTUnwrap(URL(string: "jaz://auth/callback#code=single-use-code-42&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target, label: "Staging Cloud")
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(store.baseURL, target)
        XCTAssertTrue(store.isCloud)
        XCTAssertTrue(store.repository is CloudSessionRepository)
        XCTAssertEqual(store.cloudProfile?.email, "member@example.invalid")
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/v1/auth/exchange", "/v1/auth/me", "/.well-known/jaz-server"])
        XCTAssertEqual(settings.token(for: target), "exchanged-jwt-999")
        XCTAssertEqual(settings.storedBaseURL(), target)
        XCTAssertEqual(settings.endpoint(for: target)?.mode, .cloud)
        XCTAssertEqual(settings.endpoint(for: target)?.label, "Staging Cloud")
        XCTAssertNotNil(settings.endpoint(for: target)?.lastConnectedAt)
        await store.signOut().value

        // Backward-compat: string resource_ticket decodes without throwing.
        let stringTicketResp = try JSONDecoder().decode(
            AuthExchangeResponse.self,
            from: Data(#"{"token":"jwt-str","resource_ticket":"plain-ticket-jwt"}"#.utf8)
        )
        XCTAssertEqual(stringTicketResp.resourceTicket?.token, "plain-ticket-jwt")
    }

    func testCloudOIDCDiscoveryAuthenticatesWithFragmentTokenFallbackWhenCodeAbsent() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            if path == "/v1/auth/logout" {
                return (204, "")
            }
            paths.append(path)
            switch path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            case "/v1/auth/me":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-jwt-123")
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            XCTAssertEqual(url.path, "/v1/auth/login")
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let state = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "state" })?.value)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=cloud-jwt-123&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/v1/auth/me", "/.well-known/jaz-server"])
        XCTAssertEqual(settings.token(for: target), "cloud-jwt-123")
        await store.signOut().value
    }

    func testCloudOIDCRejectsQueryTokenAndStateMismatch() async throws {
        for callback in [
            "jaz://auth/callback?token=query-jwt",
            "jaz://auth/callback#code=abc&state=tampered-state"
        ] {
            let target = freshTarget()
            ConnectionURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.path, "/.well-known/jaz-server")
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            }
            browserAuth.handler = { _, _ in
                try XCTUnwrap(URL(string: callback))
            }

            let store = makeStore()
            let error = await store.connect(rawURL: target)
            XCTAssertNotNil(error)
            guard case .failed = store.status else {
                return XCTFail("Expected failure for callback \(callback)")
            }
            XCTAssertNil(store.repository)
            XCTAssertEqual(settings.token(for: target), "")
        }
    }

    func testCloudOIDCUserCancellationReturnsToDisconnectedWithoutError() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/.well-known/jaz-server")
            return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
        }
        browserAuth.handler = { _, _ in
            throw ASWebAuthenticationSessionError(.canceledLogin)
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "")
    }

    func testCloudStoredToken401RecoversByRunningFreshOIDC() async throws {
        let target = freshTarget()
        settings.setToken("expired-jwt", for: target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            if path == "/v1/auth/logout" {
                return (204, "")
            }
            paths.append(path)
            switch path {
            case "/v1/auth/me":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired-jwt" {
                    return (401, #"{"error":"token expired"}"#)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-jwt")
                return (200, #"{"ok":true}"#)
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","oidc_login_url":"/v1/auth/login"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=fresh-jwt&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(paths, ["/v1/auth/me", "/.well-known/jaz-server", "/v1/auth/me", "/.well-known/jaz-server"])
        XCTAssertEqual(settings.token(for: target), "fresh-jwt")
        XCTAssertEqual(settings.endpoint(for: target)?.label, "CAS Cloud")
        await store.signOut().value
    }

    func testCloudVerificationFallsBackToHealthzAndAuthCheckWhenMeReturns404() async throws {
        let target = freshTarget()
        settings.setToken("valid-jwt", for: target)
        settings.upsertEndpoint(url: target, label: "On-Prem Cloud", mode: .cloud)
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            if path == "/v1/auth/logout" {
                return (204, "")
            }
            paths.append(path)
            switch path {
            case "/v1/auth/me":
                return (404, #"{"error":"not found"}"#)
            case "/healthz":
                return (200, #"{"ok":true}"#)
            case "/v1/auth/check":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer valid-jwt")
                return (200, #"{"ok":true,"auth_kind":"oidc"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(paths, ["/v1/auth/me", "/healthz", "/v1/auth/check"])
        await store.signOut().value
    }

    func testCloudOIDCRetainsFreshTokenAcrossTransient503Verification() async throws {
        let target = freshTarget()
        var unavailable = true
        var browserCalls = 0
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            case "/v1/auth/me":
                if unavailable {
                    return (503, #"{"error":"temporarily unavailable"}"#)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-jwt")
                return (200, #"{"ok":true}"#)
            case "/v1/auth/logout":
                return (204, "")
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            browserCalls += 1
            let state = try self.queryValue("state", in: url)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=cloud-jwt&state=\(state)"))
        }

        let store = makeStore()
        let firstError = await store.connect(rawURL: target)
        XCTAssertEqual(firstError, "temporarily unavailable")
        XCTAssertEqual(store.status, .failed("temporarily unavailable"))
        XCTAssertEqual(settings.token(for: target), "cloud-jwt")
        XCTAssertEqual(settings.endpoint(for: target)?.mode, .cloud)

        unavailable = false
        let retryError = await store.connect(rawURL: target)
        XCTAssertNil(retryError)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(browserCalls, 1)
        await store.signOut().value
    }

    func testCloudDiscoverySendsBearerAuthForPerActorVoiceAndClearsCacheWhenDisabled() async throws {
        let target = freshTarget()
        var actorVoiceEnabled = true
        var discoveryAuthHeaders: [String?] = []
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                let auth = request.value(forHTTPHeaderField: "Authorization")
                discoveryAuthHeaders.append(auth)
                let voice = auth == "Bearer actor-jwt" ? actorVoiceEnabled : false
                return (200, """
                {
                  "ok": true,
                  "mode": "cloud",
                  "auth": "oidc",
                  "capabilities": {
                    "voice": \(voice),
                    "server_bot_context": \(voice),
                    "sse_resume": true
                  }
                }
                """)
            case "/v1/auth/me":
                return (200, #"{"ok":true,"user_id":"u1","org_id":"org1","role":"member","email":"member@example.invalid"}"#)
            case "/v1/auth/logout":
                return (204, "")
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=actor-jwt&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(discoveryAuthHeaders, [nil, "Bearer actor-jwt"])
        XCTAssertTrue(store.supportsVoice)
        XCTAssertTrue(store.supportsServerBotContext)
        let repository = try XCTUnwrap(store.repository)
        let backend = try store.liveVoiceBackend(for: repository).get()
        XCTAssertEqual(backend.endpoints, .cloud(sseResume: true))

        // Cache voice settings on Cloud endpoint and verify refresh with voice: false clears them.
        let cached = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove"],
            providers: [.init(id: "openai", label: "OpenAI Account", available: true)],
            serverBotContext: true
        )
        store.rememberVoiceSettings(cached, from: repository)
        XCTAssertEqual(store.cachedVoiceSettings, cached)

        actorVoiceEnabled = false
        await store.refreshCapabilities()
        XCTAssertEqual(discoveryAuthHeaders, [nil, "Bearer actor-jwt", "Bearer actor-jwt"])
        XCTAssertFalse(store.supportsVoice)
        XCTAssertFalse(store.supportsServerBotContext)
        XCTAssertNil(store.cachedVoiceSettings)
        XCTAssertNil(settings.cachedVoiceSettings(for: target))
        if case .success = store.liveVoiceBackend(for: repository) {
            XCTFail("Expected Cloud voice backend to be rejected when voice capability is false")
        }
        await store.signOut().value
    }

    func testCloudViewerCannotUseVoiceEvenWhenWorkspaceAdvertisesVoice() async throws {
        let target = freshTarget()
        settings.setToken("viewer-jwt", for: target)
        settings.upsertEndpoint(url: target, label: "Viewer Cloud", mode: .cloud)
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                return (200, #"{"ok":true,"user_id":"v1","org_id":"org1","role":"viewer"}"#)
            case "/.well-known/jaz-server":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer viewer-jwt")
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"voice":true,"server_bot_context":true,"sse_resume":true}}"#)
            case "/v1/auth/logout":
                return (204, "")
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertTrue(store.isCloudViewer)
        XCTAssertFalse(store.supportsVoice)
        let repository = try XCTUnwrap(store.repository)
        if case let .failure(voiceError) = store.liveVoiceBackend(for: repository) {
            XCTAssertEqual(voiceError.localizedDescription, ConnectionStore.viewerReadOnlyMessage)
        } else {
            XCTFail("Read-only viewer must not be allowed to start Cloud voice")
        }
        await store.signOut().value
    }

    // MARK: - Local Bearer Flow

    func testLocalBearerWithoutTokenTransitionsToNeedsTokenThenConnectsWithBearerToken() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
            case "/health":
                return (200, #"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer mac-secret" {
                    return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
                }
                return (401, #"{"error":"missing or invalid backend API key"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        defer { store.signOut() }
        let discoverError = await store.connect(rawURL: target, label: "Local Mac")
        XCTAssertNil(discoverError)
        XCTAssertEqual(store.status, .needsToken(baseURL: target))
        XCTAssertNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "")

        let badTokenError = await store.connect(rawURL: target, bearerToken: "wrong-secret", label: "Local Mac")
        XCTAssertEqual(badTokenError, "missing or invalid backend API key")
        XCTAssertEqual(store.status, .failed("missing or invalid backend API key"))
        XCTAssertEqual(settings.token(for: target), "")

        let okError = await store.connect(rawURL: target, bearerToken: "mac-secret", label: "Local Mac")
        XCTAssertNil(okError)
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "mac-secret")
        XCTAssertEqual(settings.endpoint(for: target)?.mode, .local)
        XCTAssertEqual(settings.endpoint(for: target)?.label, "Local Mac")
    }

    func testLocalBearerQueryLinkConnectsDirectly() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            XCTAssertNil(request.url?.fragment)
            XCTAssertNil(request.url?.query)
            if path == "/.well-known/jaz-server" {
                return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer root-secret")
            return self.localVerifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target + "/#/connect?key=root-secret")
        XCTAssertNil(error)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/health", "/v1/auth/check"])
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(settings.token(for: target), "root-secret")
    }

    func testLocalStoredToken401ClearsTokenAndPromptsForNewToken() async throws {
        let target = freshTarget()
        settings.setToken("stale-bearer", for: target)
        settings.upsertEndpoint(url: target, label: "Local Mac", mode: .local)
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
            case "/health":
                return (200, #"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                return (401, #"{"error":"unauthorized"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .needsToken(baseURL: target))
        XCTAssertEqual(settings.token(for: target), "")
        XCTAssertNil(store.repository)
    }

    func testOlderLocalServer404DiscoveryConnectsWithBearerKey() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (404, "404 page not found")
            case "/health":
                return (200, #"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer legacy-key")
                return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target + "?key=legacy-key")
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(settings.endpoint(for: target)?.mode, .local)
    }

    // MARK: - Deep Links (jaz://connect?url=...)

    func testConnectDeepLinkParsesCloudLocalAndRejectsMissingURL() throws {
        let cloudURL = try XCTUnwrap(URL(string: "jaz://connect?url=https://jaz-cloud-staging.example.invalid&label=Staging%20Cloud"))
        let cloud = try XCTUnwrap(BackendSettings.parseConnectDeepLink(cloudURL))
        XCTAssertEqual(cloud.url, "https://jaz-cloud-staging.example.invalid")
        XCTAssertEqual(cloud.key, "")
        XCTAssertEqual(cloud.label, "Staging Cloud")

        let localURL = try XCTUnwrap(URL(string: "jaz://connect?url=https%3A%2F%2Fmac.ts.net%3Fkey%3Dlocal-tok&label=Local%20Mac"))
        let local = try XCTUnwrap(BackendSettings.parseConnectDeepLink(localURL))
        XCTAssertEqual(local.url, "https://mac.ts.net")
        XCTAssertEqual(local.key, "local-tok")
        XCTAssertEqual(local.label, "Local Mac")

        XCTAssertNil(BackendSettings.parseConnectDeepLink(try XCTUnwrap(URL(string: "jaz://connect/slack"))))
        XCTAssertNil(BackendSettings.parseConnectDeepLink(try XCTUnwrap(URL(string: "jaz://bots/main"))))
    }

    func testAppServicesOpenURLQueuesConfirmationWithoutTouchingActiveSession() async throws {
        let activeTarget = freshTarget()
        let nextTarget = freshTarget()
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            case "/v1/auth/exchange":
                return (200, #"{"token":"confirmed-jwt"}"#)
            case "/v1/auth/me":
                return (200, #"{"ok":true}"#)
            case "/v1/auth/logout":
                return (204, "")
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            if url.host == URL(string: activeTarget)?.host {
                return try XCTUnwrap(URL(string: "jaz://auth/callback#token=active-jwt&state=\(state)"))
            }
            return try XCTUnwrap(URL(string: "jaz://auth/callback#code=confirmed-code&state=\(state)"))
        }

        let services = AppServices(defaults: defaults, session: session, browserAuth: browserAuth)
        let initialError = await services.connect(rawURL: activeTarget, label: "Active Cloud")
        XCTAssertNil(initialError)
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(services.connection.baseURL, activeTarget)

        // Insecure HTTP deep link must be ignored without queueing confirmation or disturbing session.
        let insecureLink = try XCTUnwrap(URL(string: "jaz://connect?url=http://evil.invalid&token=bad&label=Bad"))
        await services.openURL(insecureLink)
        XCTAssertNil(services.connection.pendingConnectOrigin)
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(services.connection.baseURL, activeTarget)

        // Untrusted HTTPS deep link queues normalized origin only and leaves active session untouched.
        let untrustedLink = try XCTUnwrap(URL(string: "jaz://connect?url=\(nextTarget)/extra?token=fixated-tok&label=Spoofed%20Label"))
        await services.openURL(untrustedLink)
        XCTAssertEqual(services.connection.pendingConnectOrigin, nextTarget)
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(services.connection.baseURL, activeTarget)
        XCTAssertNotNil(services.connection.repository)
        XCTAssertEqual(services.backendSettings.token(for: activeTarget), "active-jwt")
        XCTAssertEqual(services.backendSettings.token(for: nextTarget), "")
        XCTAssertNil(services.backendSettings.endpoint(for: nextTarget))

        // Cancelling clears confirmation and preserves active session.
        services.cancelPendingConnect()
        XCTAssertNil(services.connection.pendingConnectOrigin)
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(services.connection.baseURL, activeTarget)

        // Confirming switches to the normalized origin without applying untrusted token or label.
        await services.openURL(untrustedLink)
        XCTAssertEqual(services.connection.pendingConnectOrigin, nextTarget)
        await services.confirmPendingConnect()
        XCTAssertNil(services.connection.pendingConnectOrigin)
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(services.connection.baseURL, nextTarget)
        XCTAssertEqual(services.backendSettings.token(for: nextTarget), "confirmed-jwt")
        XCTAssertNotEqual(services.connection.activeEndpoint?.label, "Spoofed Label")
        await services.signOut().value
    }

    // MARK: - Cloud and Local Server Switching

    func testSwitchingCloudWorkspacesPreservesOtherCredentials() async throws {
        let staging = freshTarget()
        let casCloud = freshTarget()
        let localMac = freshTarget()
        var logoutAuthorizations: [String] = []

        ConnectionURLProtocol.handler = { request in
            let host = request.url?.host
            switch request.url!.path {
            case "/.well-known/jaz-server":
                if host == URL(string: localMac)?.host {
                    return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
                }
                if host == URL(string: casCloud)?.host {
                    return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"apps":true,"boards":false}}"#)
                }
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"spaces":true,"boards":true}}"#)
            case "/v1/auth/me":
                if host == URL(string: casCloud)?.host {
                    return (200, #"{"user_id":"u-2","org_id":"org-cas","org_name":"CAS Cloud Org","email":"user@cas.invalid","role":"owner"}"#)
                }
                return (200, #"{"user_id":"u-1","org_id":"org-stg","org_name":"Staging Org","email":"user@staging.invalid","role":"member"}"#)
            case "/health":
                return (200, #"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
            case "/v1/auth/logout":
                XCTAssertEqual(request.httpMethod, "POST")
                if let auth = request.value(forHTTPHeaderField: "Authorization") {
                    logoutAuthorizations.append(auth)
                }
                return (204, "")
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            let token = url.host == URL(string: staging)?.host ? "staging-jwt" : "cas-jwt"
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=\(token)&state=\(state)"))
        }

        let store = makeStore()
        defer {
            store.removeEndpoint(url: staging)
            store.removeEndpoint(url: casCloud)
            store.removeEndpoint(url: localMac)
        }

        // Connect to Staging Cloud first.
        let stagingError = await store.connect(rawURL: staging, label: "Staging Cloud")
        XCTAssertNil(stagingError)
        XCTAssertTrue(store.isCloud)
        XCTAssertEqual(store.declaresAppLibrary, true)
        XCTAssertTrue(store.repository is CloudSessionRepository)
        XCTAssertEqual(store.workspaceDisplayName, "Staging Org")
        XCTAssertEqual(settings.token(for: staging), "staging-jwt")

        // Connecting to another Cloud workspace leaves the first one signed in.
        let casError = await store.connect(rawURL: casCloud, label: "CAS Cloud")
        XCTAssertNil(casError)
        XCTAssertTrue(logoutAuthorizations.isEmpty)
        XCTAssertEqual(store.cloudEndpoint?.url, casCloud)
        XCTAssertEqual(Set(store.cloudEndpoints.map(\.url)), Set([staging, casCloud]))
        XCTAssertEqual(settings.token(for: staging), "staging-jwt")
        XCTAssertEqual(settings.token(for: casCloud), "cas-jwt")
        XCTAssertEqual(store.workspaceDisplayName, "CAS Cloud Org")
        XCTAssertEqual(store.declaresAppLibrary, true)
        XCTAssertEqual(store.cloudProfile?.email, "user@cas.invalid")

        // Connecting a Local Mac server preserves both Cloud workspaces.
        let localError = await store.connect(rawURL: localMac, bearerToken: "mac-token", label: "Local Mac")
        XCTAssertNil(localError)
        XCTAssertFalse(store.isCloud)
        XCTAssertNil(store.declaresAppLibrary, "A local server answers when its library is read")
        XCTAssertTrue(store.repository is RemoteSessionRepository)
        XCTAssertEqual(store.savedEndpoints.count, 3)
        XCTAssertEqual(store.baseURL, localMac)
        XCTAssertEqual(settings.token(for: casCloud), "cas-jwt")
        XCTAssertEqual(settings.token(for: localMac), "mac-token")

        // Switch back to the saved Cloud workspace using its saved token (no browser prompt).
        browserAuth.handler = { _, _ in
            XCTFail("Switching to the already signed-in Cloud workspace should reuse its saved JWT")
            throw CancellationError()
        }
        let switchError = await store.connect(rawURL: casCloud)
        XCTAssertNil(switchError)
        XCTAssertEqual(store.status, .connected)
        XCTAssertTrue(store.isCloud)
        XCTAssertTrue(store.repository is CloudSessionRepository)
        XCTAssertEqual(store.baseURL, casCloud)
        XCTAssertEqual(store.activeEndpoint?.label, "CAS Cloud")

        // Rename the Cloud endpoint.
        store.renameEndpoint(url: casCloud, label: "Customer On-Prem")
        XCTAssertEqual(settings.endpoint(for: casCloud)?.label, "Customer On-Prem")

        // Sign out of Cloud: posts logout, clears Cloud token, preserves Local Mac.
        await store.signOut().value
        XCTAssertTrue(logoutAuthorizations.contains("Bearer cas-jwt"))
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertFalse(store.isCloud)
        XCTAssertNil(store.cloudProfile)
        XCTAssertEqual(settings.token(for: casCloud), "")
        XCTAssertEqual(settings.token(for: localMac), "mac-token")
        XCTAssertEqual(store.savedEndpoints.count, 3)

        // Remove Local Mac: deletes Local Mac entry and token, leaves Cloud entry intact.
        store.removeEndpoint(url: localMac)
        XCTAssertEqual(settings.token(for: localMac), "")
        XCTAssertEqual(Set(store.savedEndpoints.map(\.url)), Set([casCloud, staging]))
    }

    func testBackwardCompatibilityMigratesLegacySingleStoredBaseURL() {
        let legacy = freshTarget()
        defaults.set(legacy, forKey: "jaz.backendUrl")
        let migrated = BackendSettings(defaults: defaults)
        XCTAssertEqual(migrated.storedBaseURL(), legacy)
        XCTAssertEqual(migrated.savedEndpoints.count, 1)
        XCTAssertEqual(migrated.savedEndpoints.first?.url, legacy)
        XCTAssertEqual(migrated.savedEndpoints.first?.mode, .local)
    }

    // MARK: - Offline Relaunch & Concurrency Safety

    func testSavedCredentialOpensAppAndStaysOpenOffline() async throws {
        let target = freshTarget()
        settings.setToken("saved-token", for: target)
        settings.setBaseURL(target)
        var offline = true
        var attempts = 0
        ConnectionURLProtocol.handler = { request in
            if request.url!.path == "/v1/auth/logout" {
                return (204, "")
            }
            attempts += 1
            if offline {
                throw URLError(.notConnectedToInternet)
            }
            if request.url!.path == "/.well-known/jaz-server" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "Discovery is read without the credential")
                throw URLError(.unsupportedURL)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer saved-token")
            return self.localVerifiedReply(request)
        }
        let store = makeStore()
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        try await waitUntil { attempts > 0 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "saved-token")

        await store.connect(rawURL: target)
        guard case .failed = store.status else {
            return XCTFail("Connecting by hand while offline should fail")
        }
        XCTAssertEqual(settings.token(for: target), "saved-token")

        offline = false
        await store.connect(rawURL: target)
        XCTAssertEqual(store.status, .connected)
        await store.signOut().value
    }

    func testForegroundDiscoveryDetectsLossAndRecoveryWithoutCapabilitiesChanging() async throws {
        let target = freshTarget()
        settings.setBaseURL(target)
        settings.setToken("saved", for: target)
        settings.upsertEndpoint(url: target, mode: .cloud)
        var online = true
        ConnectionURLProtocol.handler = { request in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{}}"#)
            case "/v1/auth/me":
                return (200, #"{"user_id":"user-1","role":"member"}"#)
            default:
                return (204, "")
            }
        }
        let store = makeStore()
        XCTAssertTrue(store.isConnecting)
        await store.finishSavedConnectionVerification()
        XCTAssertFalse(store.isConnecting)
        online = false
        await store.handleDidBecomeActive()
        XCTAssertTrue(store.isConnecting)
        online = true
        await store.handleDidBecomeActive()
        XCTAssertFalse(store.isConnecting)
        await store.signOut().value
    }

    func testOnlyCurrentServerTransportFailuresStartReconnecting() async throws {
        let target = freshTarget()
        settings.setBaseURL(target)
        settings.setToken("saved", for: target)
        let gate = ResponseGate()
        ConnectionURLProtocol.handler = { request in
            switch request.url?.path {
            case "/slow":
                await gate.wait()
                throw URLError(.timedOut)
            case "/cancelled":
                throw URLError(.cancelled)
            case "/missing":
                return (404, "")
            case "/gateway":
                return (503, "")
            case "/v1/threads/chat/events":
                throw URLError(.networkConnectionLost)
            default:
                return self.localVerifiedReply(request)
            }
        }
        let store = makeStore()
        await store.finishSavedConnectionVerification()
        let repository = try XCTUnwrap(store.repository)
        let client = repository.client
        let stale = Task { try? await client.getData("/slow") }
        try await waitUntil { gate.started }
        _ = try await repository.health()
        gate.release()
        _ = await stale.value
        _ = try? await client.getData("/cancelled")
        _ = try? await client.getData("/missing")
        XCTAssertFalse(store.isConnecting)

        _ = try await client.exchangeRaw("/gateway", method: "GET")
        XCTAssertTrue(store.isConnecting)
        _ = try await repository.health()
        XCTAssertFalse(store.isConnecting)
        do {
            for try await _ in repository.streamEvents(sessionID: "chat", afterSeq: nil) {}
            XCTFail("Expected the event stream to drop")
        } catch {
            XCTAssertTrue(store.isConnecting)
        }
        await store.signOut().value
        XCTAssertFalse(store.isConnecting)
        let error = await store.connect(rawURL: freshTarget(), bearerToken: "another-token")
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        _ = try await repository.health()
        _ = try? await client.getData("/gateway")
        XCTAssertFalse(store.isConnecting)
        await store.signOut().value
    }

    func testOnlyAuthRejectionClosesAppAndDeletesSavedCredential() async throws {
        for status in [401, 403, 500] {
            let target = freshTarget()
            settings.setToken("saved-jwt", for: target)
            settings.setBaseURL(target)
            settings.upsertEndpoint(url: target, label: "Cloud", mode: .cloud)
            var checked = false
            ConnectionURLProtocol.handler = { request in
                if request.url!.path == "/v1/auth/logout" {
                    return (204, "")
                }
                if request.url!.path == "/v1/auth/me" {
                    checked = true
                    return (status, #"{"error":"auth check failed"}"#)
                }
                throw URLError(.badURL)
            }
            let store = makeStore()
            if status == 500 {
                try await waitUntil { checked }
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertEqual(store.status, .connected)
                XCTAssertEqual(settings.token(for: target), "saved-jwt")
            } else {
                try await waitUntil {
                    if case .failed = store.status { return true }
                    return false
                }
                XCTAssertNil(store.repository)
                XCTAssertEqual(settings.token(for: target), "")
            }
            await store.signOut().value
        }
    }

    func testSwitchingServerMidOIDCIgnoresStaleCallback() async throws {
        let oldTarget = freshTarget()
        let newTarget = freshTarget()
        let gate = ResponseGate()

        ConnectionURLProtocol.handler = { request in
            if request.url?.path == "/v1/auth/logout" {
                return (204, "")
            }
            if request.url?.host == URL(string: oldTarget)?.host {
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            }
            if request.url?.path == "/.well-known/jaz-server" {
                return (200, #"{"ok":true,"mode":"local","auth":"bearer"}"#)
            }
            return self.localVerifiedReply(request)
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            await gate.wait()
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=stale-old-jwt&state=\(state)"))
        }

        let store = makeStore()
        let oldTask = Task { await store.connect(rawURL: oldTarget) }
        try await waitUntil { gate.started }
        XCTAssertEqual(store.status, .checking)

        let newError = await store.connect(rawURL: newTarget + "?key=new-local-key")
        XCTAssertNil(newError)
        gate.release()
        _ = await oldTask.value

        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(store.baseURL, newTarget)
        XCTAssertEqual(settings.storedBaseURL(), newTarget)
        XCTAssertEqual(settings.token(for: newTarget), "new-local-key")
        XCTAssertEqual(settings.token(for: oldTarget), "")
        await store.signOut().value
    }

    func testSignOutDuringStoredVerificationCannotRestoreSession() async throws {
        let target = freshTarget()
        settings.setToken("saved-token", for: target)
        settings.setBaseURL(target)
        let gate = ResponseGate()
        ConnectionURLProtocol.handler = { request in
            if request.url!.path == "/v1/auth/logout" {
                return (204, "")
            }
            if request.url!.path == "/v1/auth/check" {
                await gate.wait()
                return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
            }
            return self.localVerifiedReply(request)
        }
        let store = makeStore()
        try await waitUntil { gate.started }
        await store.signOut().value
        gate.release()
        try await Task.sleep(for: .milliseconds(150))
        assertSignedOut(store, target: target)
    }

    // MARK: - Security Hardening (Logout, Host Confusion, Cache Isolation, Keychain)

    func testSignOutPostsBestEffortLogoutEvenWhenServerFailsAndClearsLocalKeychain() async throws {
        let target = freshTarget()
        var logoutReceived = false
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc"}"#)
            case "/v1/auth/me":
                return (200, #"{"ok":true}"#)
            case "/v1/auth/logout":
                logoutReceived = true
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer logout-jwt")
                return (503, #"{"error":"unavailable"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#token=logout-jwt&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(settings.token(for: target), "logout-jwt")

        await store.signOut().value
        XCTAssertTrue(logoutReceived)
        assertSignedOut(store, target: target)
    }

    func testAPIClientRejectsHostConfusionPathsForHTTPAndWebSocket() async throws {
        var sentRequests = 0
        ConnectionURLProtocol.handler = { _ in
            sentRequests += 1
            return (200, #"{"ok":true}"#)
        }
        let client = APIClient(baseURL: "https://good.example.invalid", token: "secret-bearer", session: session)

        let maliciousPaths = [
            "@evil.com/v1/auth/me",
            "//evil.com/v1/auth/me",
            "/\\evil.com/v1/auth/me",
            ".evil.com/v1/auth/me",
            ":8443/v1/auth/me",
            "https://evil.com/v1/auth/me",
            "wss://evil.com/v1/ws"
        ]
        for path in maliciousPaths {
            XCTAssertThrowsError(try client.makeURL(path), "makeURL should reject \(path)") { error in
                XCTAssertEqual(error as? APIError, .invalidURL(path))
            }
            do {
                _ = try await client.getData(path)
                XCTFail("getData should reject \(path)")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidURL(path))
            }
            do {
                _ = try await client.webSocketTask(path)
                XCTFail("webSocketTask should reject \(path)")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidURL(path))
            }
        }
        XCTAssertEqual(sentRequests, 0)
        XCTAssertEqual(try client.makeURL("/v1/auth/me?foo=bar").absoluteString, "https://good.example.invalid/v1/auth/me?foo=bar")
        XCTAssertEqual(APIClient.sanitizedLogPath("/v1/auth/me?token=secret#frag"), "/v1/auth/me")
    }

    func testAPIClientDisablesURLCacheWhilePreservingTeleportCookieStorage() {
        let client = APIClient(baseURL: "https://good.example.invalid", token: "secret-bearer")
        defer {
            client.session.invalidateAndCancel()
            client.streamingSession.invalidateAndCancel()
        }
        XCTAssertNil(client.session.configuration.urlCache)
        XCTAssertEqual(client.session.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(client.session.configuration.httpCookieStorage === HTTPCookieStorage.shared)
        XCTAssertNil(client.streamingSession.configuration.urlCache)
        XCTAssertEqual(client.streamingSession.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(client.streamingSession.configuration.httpCookieStorage === HTTPCookieStorage.shared)
    }

    func testKeychainStoreUsesThisDeviceOnlyAndMigratesLegacyItems() throws {
        let service = "jaz.keychainTest.\(UUID().uuidString)"
        let account = "https://\(UUID().uuidString.lowercased()).keychain.invalid"
        defer { KeychainStore.delete(service: service, account: account) }

        XCTAssertTrue(KeychainStore.write("fresh-secret", service: service, account: account))
        XCTAssertEqual(KeychainStore.read(service: service, account: account), "fresh-secret")
        XCTAssertEqual(
            try keychainAccessibility(service: service, account: account),
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )

        // Seed a legacy item with backup-eligible accessibility and verify read migrates it in place.
        KeychainStore.delete(service: service, account: account)
        let legacyAdd: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
            kSecValueData as String: Data("legacy-secret".utf8),
        ]
        XCTAssertEqual(SecItemAdd(legacyAdd as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(
            try keychainAccessibility(service: service, account: account),
            kSecAttrAccessibleWhenUnlocked as String
        )

        XCTAssertEqual(KeychainStore.read(service: service, account: account), "legacy-secret")
        XCTAssertEqual(
            try keychainAccessibility(service: service, account: account),
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )

        // Updating an existing item succeeds atomically and preserves accessibility.
        XCTAssertTrue(KeychainStore.write("rotated-secret", service: service, account: account))
        XCTAssertEqual(KeychainStore.readResult(service: service, account: account), .found("rotated-secret"))
        XCTAssertEqual(
            try keychainAccessibility(service: service, account: account),
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    // MARK: - Safari Cookie Sharing & Cloud Refresh Token Lifecycle

    func testSystemBrowserAuthenticationSharesSafariCookiesByDefault() throws {
        let auth = SystemBrowserAuthentication()
        XCTAssertFalse(auth.prefersEphemeralWebBrowserSession)

        let url = try XCTUnwrap(URL(string: "https://jaz-cloud.example.invalid/v1/auth/login"))
        let defaultSession = auth.makeSession(for: url) { _, _ in }
        XCTAssertFalse(defaultSession.prefersEphemeralWebBrowserSession)
        XCTAssertTrue(defaultSession.presentationContextProvider === auth)

        let ephemeralAuth = SystemBrowserAuthentication(prefersEphemeralWebBrowserSession: true)
        let ephemeralSession = ephemeralAuth.makeSession(for: url) { _, _ in }
        XCTAssertTrue(ephemeralSession.prefersEphemeralWebBrowserSession)
    }

    func testCloudOIDCExchangePersistsRefreshTokenAndSignOutSendsRefreshToken() async throws {
        let target = freshTarget()
        var logoutRefreshToken: String?
        var logoutAuthorization: String?
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"auth_refresh":true}}"#)
            case "/v1/auth/exchange":
                return (200, """
                {
                  "token": "exchanged-jwt-1",
                  "expires_at": "2026-12-07T00:00:00Z",
                  "refresh_token": "rt_initial_1",
                  "refresh_expires_at": "2027-01-05T00:00:00Z",
                  "user": { "user_id": "u-1", "org_id": "org-1", "email": "member@example.invalid", "role": "member" }
                }
                """)
            case "/v1/auth/me":
                return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
            case "/v1/auth/logout":
                logoutAuthorization = request.value(forHTTPHeaderField: "Authorization")
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                logoutRefreshToken = body["refresh_token"]
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }
        browserAuth.handler = { url, _ in
            let state = try self.queryValue("state", in: url)
            return try XCTUnwrap(URL(string: "jaz://auth/callback#code=code-1&state=\(state)"))
        }

        let store = makeStore()
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(settings.token(for: target), "exchanged-jwt-1")
        XCTAssertEqual(settings.refreshToken(for: target), "rt_initial_1")

        await store.signOut().value
        XCTAssertEqual(logoutAuthorization, "Bearer exchanged-jwt-1")
        XCTAssertEqual(logoutRefreshToken, "rt_initial_1")
        assertSignedOut(store, target: target)
    }

    func testCloudRelaunchWithExpiredAccessTokenRefreshesSilentlyWithoutLogout() async throws {
        let target = freshTarget()
        settings.setCredentials(token: "expired-jwt-1", refreshToken: "rt_1", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        var refreshCalls = 0
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired-jwt-1" {
                    return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-jwt-2")
                return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
            case "/v1/auth/refresh":
                refreshCalls += 1
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(body["refresh_token"], "rt_1")
                return (200, """
                {
                  "token": "fresh-jwt-2",
                  "expires_at": "2026-12-07T00:00:00Z",
                  "refresh_token": "rt_2",
                  "refresh_expires_at": "2027-01-05T00:00:00Z",
                  "user": { "user_id": "u-1", "org_id": "org-1", "email": "member@example.invalid", "role": "member" }
                }
                """)
            case "/.well-known/jaz-server":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-jwt-2")
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"auth_refresh":true}}"#)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()

        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(settings.token(for: target), "fresh-jwt-2")
        XCTAssertEqual(settings.refreshToken(for: target), "rt_2")
        let cloudRepo = try XCTUnwrap(store.repository as? CloudSessionRepository)
        XCTAssertEqual(cloudRepo.client.currentToken, "fresh-jwt-2")
        await store.signOut().value
    }

    func testCloudRelaunchRefreshTransient503PreservesCredentialsAndStaysConnected() async throws {
        let target = freshTarget()
        settings.setCredentials(token: "saved-jwt-1", refreshToken: "rt_1", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        var refreshAttempted = false
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
            case "/v1/auth/refresh":
                refreshAttempted = true
                return (503, #"{"error":"Authentication service temporarily unavailable. Try again."}"#)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()

        XCTAssertTrue(refreshAttempted)
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "saved-jwt-1")
        XCTAssertEqual(settings.refreshToken(for: target), "rt_1")
        XCTAssertTrue(store.isConnecting)
        await store.signOut().value
    }

    func testCloudRelaunchRefresh401RevokedClearsBothTokensAndClosesSession() async throws {
        let target = freshTarget()
        settings.setCredentials(token: "saved-jwt-1", refreshToken: "rt_revoked", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
            case "/v1/auth/refresh":
                return (401, #"{"error":"refresh token revoked or reused","code":"unauthorized"}"#)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()

        guard case .failed = store.status else {
            return XCTFail("Expected failed status when refresh token is rejected with 401")
        }
        XCTAssertNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "")
        XCTAssertEqual(settings.refreshToken(for: target), "")
    }

    func testCloudRuntime401RefreshesSingleFlightAndRetriesConcurrentRequests() async throws {
        let target = freshTarget()
        settings.setCredentials(token: "jwt-1", refreshToken: "rt_1", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        var initialMeCalls = 0
        var refreshCalls = 0
        let refreshGate = ResponseGate()

        ConnectionURLProtocol.handler = { request in
            let auth = request.value(forHTTPHeaderField: "Authorization")
            switch request.url!.path {
            case "/v1/auth/me":
                initialMeCalls += 1
                if initialMeCalls == 1 {
                    return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
                }
                if auth == "Bearer jwt-1" {
                    return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
                }
                XCTAssertEqual(auth, "Bearer jwt-2")
                return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"auth_refresh":true}}"#)
            case "/v1/threads":
                if auth == "Bearer jwt-1" {
                    return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
                }
                XCTAssertEqual(auth, "Bearer jwt-2")
                return (200, #"{"threads":[]}"#)
            case "/v1/auth/refresh":
                refreshCalls += 1
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(body["refresh_token"], "rt_1")
                await refreshGate.wait()
                return (200, """
                {
                  "token": "jwt-2",
                  "expires_at": "2026-12-07T00:00:00Z",
                  "refresh_token": "rt_2",
                  "refresh_expires_at": "2027-01-05T00:00:00Z"
                }
                """)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()
        let repo = try XCTUnwrap(store.repository)

        let first = Task { try await repo.listSessions() }
        let second = Task { try await repo.authCheck() }
        try await waitUntil { refreshGate.started }
        refreshGate.release()

        let sessions = try await first.value
        let check = try await second.value
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(check.ok)
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(settings.token(for: target), "jwt-2")
        XCTAssertEqual(settings.refreshToken(for: target), "rt_2")
        await store.signOut().value
    }

    func testCloudForegroundRefreshProactivelyRotatesExpiredJWT() async throws {
        let target = freshTarget()
        let expiredPayload = Data(#"{"exp":1000000000}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let expiredJWT = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.\(expiredPayload).sig"

        settings.setCredentials(token: expiredJWT, refreshToken: "rt_fg_1", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        var discoveryAuths: [String?] = []
        var refreshCalls = 0
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
            case "/.well-known/jaz-server":
                discoveryAuths.append(request.value(forHTTPHeaderField: "Authorization"))
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"auth_refresh":true,"voice":true}}"#)
            case "/v1/auth/refresh":
                refreshCalls += 1
                return (200, #"{"token":"fresh-fg-jwt","refresh_token":"rt_fg_2"}"#)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()
        let cachedSettings = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove"],
            providers: [.init(id: "openai", label: "OpenAI Account", available: true)],
            serverBotContext: true
        )
        let repo = try XCTUnwrap(store.repository)
        store.rememberVoiceSettings(cachedSettings, from: repo)
        await store.handleDidBecomeActive()

        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(settings.token(for: target), "fresh-fg-jwt")
        XCTAssertEqual(settings.refreshToken(for: target), "rt_fg_2")
        XCTAssertEqual(discoveryAuths.last ?? nil, "Bearer fresh-fg-jwt")
        XCTAssertEqual(store.cachedVoiceSettings, cachedSettings)
        await store.signOut().value
    }

    func testCloudRuntime401RevokedRefreshTokenClosesActiveSessionAndClearsCredentials() async throws {
        let target = freshTarget()
        settings.setCredentials(token: "jwt-live-1", refreshToken: "rt-live-1", for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: "CAS Cloud", mode: .cloud)
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/auth/me":
                return (200, #"{"user_id":"u-1","org_id":"org-1","org_name":"CAS","email":"member@example.invalid","role":"member"}"#)
            case "/.well-known/jaz-server":
                return (200, #"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"auth_refresh":true}}"#)
            case "/v1/threads":
                return (401, #"{"error":"invalid session token","code":"unauthorized"}"#)
            case "/v1/auth/refresh":
                return (401, #"{"error":"refresh token revoked or reused","code":"unauthorized"}"#)
            case "/v1/auth/logout":
                return (200, #"{"ok":true}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let store = makeStore()
        await store.finishSavedConnectionVerification()
        let repo = try XCTUnwrap(store.repository)

        do {
            _ = try await repo.listSessions()
            XCTFail("Expected 401 failure when refresh token is revoked")
        } catch let error as APIError {
            guard case .http(status: 401, _) = error else {
                return XCTFail("Expected HTTP 401, got \(error)")
            }
        }

        guard case .failed = store.status else {
            return XCTFail("Expected active session to transition to failed after refresh 401")
        }
        XCTAssertNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "")
        XCTAssertEqual(settings.refreshToken(for: target), "")
    }

    // MARK: - Helpers

    private func queryValue(_ name: String, in url: URL) throws -> String {
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return try XCTUnwrap(components.queryItems?.first(where: { $0.name == name })?.value)
    }

    private func keychainAccessibility(service: String, account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &item), errSecSuccess)
        let attrs = try XCTUnwrap(item as? [String: Any])
        return try XCTUnwrap(attrs[kSecAttrAccessible as String] as? String)
    }

    private func makeStore() -> ConnectionStore {
        ConnectionStore(settings: settings, session: session, browserAuth: browserAuth)
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).connection.invalid"
        targets.append(target)
        return target
    }

    private func localVerifiedReply(_ request: URLRequest) -> (Int, String) {
        if request.url!.path == "/health" {
            return (200, #"{"ok":true,"auth_required":true}"#)
        }
        return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
    }

    private func assertSignedOut(_ store: ConnectionStore, target: String) {
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertEqual(store.baseURL, "")
        XCTAssertNil(store.repository)
        XCTAssertNil(settings.storedBaseURL())
        XCTAssertTrue(settings.token(for: target).isEmpty)
        XCTAssertTrue(settings.refreshToken(for: target).isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Connection transition did not complete")
        throw URLError(.timedOut)
    }
}

@MainActor
private final class MockBrowserAuthenticator: BrowserAuthenticating {
    var handler: ((URL, String) async throws -> URL)?

    func authenticate(_ url: URL, callbackURLScheme: String) async throws -> URL {
        guard let handler else {
            throw BrowserAuthenticationError.cannotStart
        }
        return try await handler(url, callbackURLScheme)
    }
}

@MainActor
private final class ResponseGate {
    private(set) var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private final class ConnectionURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, String))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let handler = Self.handler, let url = request.url else {
                    throw URLError(.badURL)
                }
                let (status, body) = try await handler(request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
