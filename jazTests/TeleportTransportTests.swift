import XCTest
@testable import jaz

final class TeleportTransportTests: XCTestCase {
    func testOnlyTeleportLaunchRedirectsRequestAuthentication() throws {
        let origin = try XCTUnwrap(URL(string: "https://jaz.example.com/health"))
        for (status, location, expected) in [
            (302, "https://proxy.example.com/web/launch/jaz.example.com?path=%2Fhealth", true),
            (307, "https://proxy.example.com/web/launch/jaz.example.com", true),
            (200, "https://proxy.example.com/web/launch/jaz.example.com", false),
            (401, "https://proxy.example.com/web/launch/jaz.example.com", false),
            (302, "http://proxy.example.com/web/launch/jaz.example.com", false),
            (302, "https://user:password@proxy.example.com/web/launch/jaz.example.com", false),
            (302, "https://example.com/login", false)
        ] {
            let response = try XCTUnwrap(HTTPURLResponse(url: origin, statusCode: status, httpVersion: nil, headerFields: ["Location": location]))
            XCTAssertEqual(TeleportTransport.loginURL(in: response) != nil, expected)
        }
    }

    func testBackendErrorsAndSuccessfulMutationsAreNeverReplayed() async throws {
        let url = try XCTUnwrap(URL(string: "https://jaz.example.com/v1/messages"))
        for status in [200, 201, 401, 403, 500] {
            var calls = 0
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            let result = try await TeleportTransport.perform(URLRequest(url: url)) { _ in
                calls += 1
                return (Data(), response)
            }
            XCTAssertEqual(calls, 1)
            XCTAssertEqual((result.1 as? HTTPURLResponse)?.statusCode, status)
        }
    }

    func testCancelledRequestDoesNotReachTheTransport() async throws {
        let url = try XCTUnwrap(URL(string: "https://jaz.example.com/v1/messages"))
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TeleportTransport.perform(URLRequest(url: url)) { _ -> (Data, URLResponse) in
                XCTFail("A cancelled task must not start a request")
                throw URLError(.unknown)
            }
        }
        do {
            _ = try await request.value
            XCTFail("Expected a cancellation error")
        } catch is CancellationError {
        }
    }

    @MainActor
    func testConcurrentRequestsShareLoginAndLateRedirectDoesNotReopenIt() async throws {
        let authentication = TeleportAuthentication()
        let origin = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).example.com"))
        defer { authentication.clear(for: origin.absoluteString) }
        let revision = await authentication.prepare(for: origin)
        let first = Task { try await authentication.authenticate(origin: origin, revision: revision) }
        let second = Task { try await authentication.authenticate(origin: origin, revision: revision) }
        defer { first.cancel(); second.cancel() }
        for _ in 0..<100 where authentication.challenge == nil { await Task.yield() }
        let challenge = try XCTUnwrap(authentication.challenge)
        let cookie = try appCookie(for: origin)
        guard authentication.complete(challenge.id, appCookies: [cookie]) else {
            return XCTFail("Application cookie was rejected")
        }
        try await first.value
        try await second.value
        XCTAssertNil(authentication.challenge)
        try await authentication.authenticate(origin: origin, revision: revision)
        XCTAssertNil(authentication.challenge)
        let renewed = await authentication.prepare(for: origin)
        XCTAssertGreaterThan(renewed, revision)
        authentication.cancel(for: origin.absoluteString)
        do {
            try await authentication.authenticate(origin: origin, revision: revision)
            XCTFail("A stale redirect bypassed sign-out")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userCancelledAuthentication) }
    }

    @MainActor
    func testCancelSuppressesRepeatedPromptsAndLateCompletion() async throws {
        let authentication = TeleportAuthentication()
        let origin = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).example.com"))
        defer { authentication.clear(for: origin.absoluteString) }
        let request = Task { try await authentication.authenticate(origin: origin, revision: 0) }
        defer { request.cancel() }
        for _ in 0..<100 where authentication.challenge == nil { await Task.yield() }
        let challenge = try XCTUnwrap(authentication.challenge)
        authentication.cancel()
        do {
            try await request.value
            XCTFail("Cancelled login succeeded")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userCancelledAuthentication) }
        XCTAssertFalse(authentication.complete(challenge.id, appCookies: [try appCookie(for: origin)]))
        do {
            try await authentication.authenticate(origin: origin, revision: 0)
            XCTFail("Cancelled login reopened")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userCancelledAuthentication) }
        XCTAssertNil(authentication.challenge)
        authentication.allowLogin(for: origin.absoluteString)
        let retry = Task { try await authentication.authenticate(origin: origin, revision: 0) }
        for _ in 0..<100 where authentication.challenge == nil { await Task.yield() }
        XCTAssertNotNil(authentication.challenge)
        retry.cancel()
        do {
            try await retry.value
            XCTFail("Cancelled task succeeded")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(authentication.challenge)
    }

    @MainActor
    func testLoginReplaysOriginalRequestOnlyOnce() async throws {
        let authentication = TeleportAuthentication.shared
        let origin = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).example.com"))
        defer { authentication.clear(for: origin.absoluteString) }
        var request = URLRequest(url: origin.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.httpBody = Data("original body".utf8)
        request.setValue("Bearer device-key", forHTTPHeaderField: "Authorization")
        let redirect = try XCTUnwrap(HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
            headerFields: ["Location": "https://proxy.example.com/web/launch/app"]))
        var sent: [URLRequest] = []
        let operation = Task {
            try await TeleportTransport.perform(request) { outgoing in
                sent.append(outgoing)
                return (Data(), redirect)
            }
        }
        defer { operation.cancel() }
        for _ in 0..<200 where authentication.challenge == nil { await Task.yield() }
        let challenge = try XCTUnwrap(authentication.challenge)
        XCTAssertEqual(sent.count, 1)
        guard authentication.complete(challenge.id, appCookies: [try appCookie(for: origin)]) else {
            return XCTFail("Application cookie was rejected")
        }
        _ = try await operation.value
        XCTAssertEqual(sent.count, 2)
        for outgoing in sent {
            XCTAssertEqual(outgoing.url, request.url)
            XCTAssertEqual(outgoing.httpBody, request.httpBody)
            XCTAssertEqual(outgoing.httpMethod, "POST")
            XCTAssertEqual(outgoing.value(forHTTPHeaderField: "Authorization"), "Bearer device-key")
        }
        XCTAssertNil(authentication.challenge)
    }

    @MainActor
    func testSignOutBlocksLateRedirectsEvenWithoutAnOpenLogin() async throws {
        let authentication = TeleportAuthentication()
        let origin = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).example.com"))
        authentication.clear(for: origin.absoluteString)
        do {
            try await authentication.authenticate(origin: origin, revision: 0)
            XCTFail("Signed-out server opened login")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userCancelledAuthentication) }
        XCTAssertNil(authentication.challenge)
    }

    @MainActor
    func testApplicationSessionSurvivesCoordinatorRestartAndSignOutErasesIt() async throws {
        let origin = try XCTUnwrap(URL(string: "https://\(UUID().uuidString.lowercased()).example.com"))
        let authentication = TeleportAuthentication()
        defer { authentication.clear(for: origin.absoluteString) }
        let login = Task { try await authentication.authenticate(origin: origin, revision: 0) }
        defer { login.cancel() }
        for _ in 0..<100 where authentication.challenge == nil { await Task.yield() }
        let challenge = try XCTUnwrap(authentication.challenge)
        guard authentication.complete(challenge.id, appCookies: [try appCookie(for: origin)]) else {
            return XCTFail("Application cookie was rejected")
        }
        try await login.value
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies(for: origin) ?? [] { storage.deleteCookie(cookie) }
        let restarted = TeleportAuthentication()
        _ = await restarted.prepare(for: origin)
        XCTAssertEqual(storage.cookies(for: origin)?.first?.value, "synthetic-session")
        restarted.clear(for: origin.absoluteString)
        let signedOut = TeleportAuthentication()
        _ = await signedOut.prepare(for: origin)
        XCTAssertTrue((storage.cookies(for: origin) ?? []).isEmpty)
    }

    func testAPIRedirectNeverForwardsSensitiveRequestToTheLoginServer() throws {
        let origin = try XCTUnwrap(URL(string: "https://jaz.example.com/v1/auth/check"))
        let login = try XCTUnwrap(URL(string: "https://proxy.example.com/web/launch/jaz.example.com"))
        var redirected = URLRequest(url: login)
        redirected.setValue("Bearer access-secret", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let response = try XCTUnwrap(HTTPURLResponse(url: origin, statusCode: 307, httpVersion: nil,
            headerFields: ["Location": login.absoluteString]))
        var called = false
        BackendRedirectDelegate.shared.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                  newRequest: redirected) { forwarded in
            called = true
            XCTAssertNil(forwarded)
        }
        XCTAssertTrue(called)
    }

    @MainActor
    private func appCookie(for origin: URL) throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [
            .name: "__Host-grv_app_session", .value: "synthetic-session",
            .domain: try XCTUnwrap(origin.host), .path: "/", .secure: "TRUE"
        ]))
    }

    @MainActor
    func testCookiesAreRestrictedToTheApplicationHost() throws {
        let origin = try XCTUnwrap(URL(string: "https://jaz.example.com"))
        for (name, domain, path, secure, expected) in [
            ("__Host-grv_app_session", "jaz.example.com", "/", true, true),
            ("__Host-grv_app_session_subject", "jaz.example.com", "/", true, true),
            ("__Host-grv_session", "jaz.example.com", "/", true, false),
            ("__Host-grv_app_session", ".example.com", "/", true, false),
            ("__Host-grv_app_session", "other.example.com", "/", true, false),
            ("__Host-grv_app_session", "jaz.example.com", "/other", true, false),
            ("__Host-grv_app_session", "jaz.example.com", "/", false, false)
        ] {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "test", .domain: domain, .path: path]
            if secure { properties[.secure] = "TRUE" }
            let cookie = try XCTUnwrap(HTTPCookie(properties: properties))
            XCTAssertEqual(TeleportAuthentication.isAppCookie(cookie, for: origin), expected)
        }
    }

    @MainActor
    func testOlderLocalServerBehindTeleportFallsBackFromHTMLDiscoveryToHealthAndConnects() async throws {
        let authentication = TeleportAuthentication.shared
        let host = "\(UUID().uuidString.lowercased()).teleport-legacy.invalid"
        let target = "https://\(host)"
        let origin = try XCTUnwrap(URL(string: target))
        let suiteName = "TeleportTransportTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = BackendSettings(defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = .shared
        configuration.protocolClasses = [TeleportLegacyURLProtocol.self]
        let session = URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)

        var paths: [String] = []
        TeleportLegacyURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let path = url.path
            paths.append(path)
            let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
            let hasSessionCookie = cookies.contains {
                $0.name == "__Host-grv_app_session" && $0.value == "synthetic-session"
            }
            guard hasSessionCookie else {
                return (
                    302,
                    ["Location": "https://proxy.example.com/web/launch/\(host)?path=%2F.well-known%2Fjaz-server"],
                    ""
                )
            }
            switch path {
            case "/.well-known/jaz-server":
                return (200, ["Content-Type": "text/html; charset=utf-8"], "<!doctype html><html><body>Jaz SPA</body></html>")
            case "/health":
                return (200, ["Content-Type": "application/json"], #"{"ok":true,"auth_required":true,"capabilities":{"session_file_read":true}}"#)
            case "/v1/auth/check":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer teleport-local-key")
                return (200, ["Content-Type": "application/json"], #"{"ok":true,"auth_kind":"bearer"}"#)
            case "/v1/auth/logout":
                return (204, [:], "")
            default:
                throw URLError(.badURL)
            }
        }

        let store = ConnectionStore(settings: settings, session: session)
        defer {
            authentication.clear(for: target)
            settings.setToken(nil, for: target)
            session.invalidateAndCancel()
            TeleportLegacyURLProtocol.handler = nil
            defaults.removePersistentDomain(forName: suiteName)
        }

        let connectTask = Task {
            await store.connect(rawURL: target, bearerToken: "teleport-local-key", label: "Legacy Teleport")
        }
        for _ in 0..<200 where authentication.challenge == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let challenge = try XCTUnwrap(authentication.challenge)
        XCTAssertEqual(challenge.origin, origin)
        guard authentication.complete(challenge.id, appCookies: [try appCookie(for: origin)]) else {
            connectTask.cancel()
            return XCTFail("Application cookie was rejected")
        }

        let error = await connectTask.value
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(store.baseURL, target)
        XCTAssertEqual(settings.endpoint(for: target)?.mode, .local)
        XCTAssertEqual(paths, ["/.well-known/jaz-server", "/.well-known/jaz-server", "/health", "/health", "/v1/auth/check"])
        await store.signOut().value
    }

    @MainActor
    func testServerDiscoveryPropagatesTeleportCancellationInsteadOfFallingBackToHealth() async throws {
        let authentication = TeleportAuthentication.shared
        let host = "\(UUID().uuidString.lowercased()).teleport-cancel.invalid"
        let target = "https://\(host)"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = .shared
        configuration.protocolClasses = [TeleportLegacyURLProtocol.self]
        let session = URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)

        var paths: [String] = []
        TeleportLegacyURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            return (302, ["Location": "https://proxy.example.com/web/launch/\(host)"], "")
        }

        defer {
            authentication.clear(for: target)
            session.invalidateAndCancel()
            TeleportLegacyURLProtocol.handler = nil
        }

        authentication.allowLogin(for: target)
        let fetchTask = Task {
            try await ServerDiscovery.fetch(from: target, session: session)
        }
        for _ in 0..<200 where authentication.challenge == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(authentication.challenge)
        authentication.cancel()

        do {
            _ = try await fetchTask.value
            XCTFail("Cancelled Teleport discovery succeeded")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .userCancelledAuthentication)
        }
        XCTAssertEqual(paths, ["/.well-known/jaz-server"])
    }
}

private final class TeleportLegacyURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, [String: String], String))?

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
                let (status, headers, body) = try await handler(request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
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
