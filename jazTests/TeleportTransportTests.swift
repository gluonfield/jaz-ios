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
        guard authentication.complete(challenge.id, browserCookies: [cookie]) else {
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
        XCTAssertFalse(authentication.complete(challenge.id, browserCookies: [try appCookie(for: origin)]))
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
        guard authentication.complete(challenge.id, browserCookies: [try appCookie(for: origin)]) else {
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
        guard authentication.complete(challenge.id, browserCookies: [try appCookie(for: origin)]) else {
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
        let origin = try XCTUnwrap(URL(string: "https://jaz.example.com/v1/devices/register"))
        let login = try XCTUnwrap(URL(string: "https://proxy.example.com/web/launch/jaz.example.com"))
        var redirected = URLRequest(url: login)
        redirected.setValue("Bearer device-secret", forHTTPHeaderField: "Authorization")
        redirected.setValue("pairing-secret", forHTTPHeaderField: "X-Jaz-Pairing-Secret")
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
}
