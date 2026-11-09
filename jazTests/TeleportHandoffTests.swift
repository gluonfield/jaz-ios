import XCTest
@testable import jaz

final class TeleportHandoffTests: XCTestCase {
    private let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"

    func testPKCEMatchesRFC7636AndDoesNotExposeVerifierInBrowserURL() throws {
        XCTAssertEqual(TeleportHandoff.challenge(for: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let origin = try XCTUnwrap(URL(string: "https://custom.example.org:8443"))
        let handoff = try TeleportHandoff(origin: origin, verifier: verifier, state: String(repeating: "A", count: 43))
        let url = handoff.authorizationURL
        XCTAssertEqual(url.host, origin.host)
        XCTAssertEqual(url.port, 8443)
        XCTAssertEqual(url.path, "/_jaz/teleport/authorize")
        XCTAssertFalse(url.absoluteString.contains(verifier))
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.map(\.name).sorted(), ["code_challenge", "state"])
        XCTAssertEqual(query.first(where: { $0.name == "code_challenge" })?.value, TeleportHandoff.challenge(for: verifier))
    }

    func testCallbackRequiresMatchingStateAndExactDestination() throws {
        let origin = try XCTUnwrap(URL(string: "https://custom.example.org"))
        let handoff = try TeleportHandoff(origin: origin, verifier: verifier, state: verifier)
        let query = "?state=\(verifier)&code=\(verifier)"
        XCTAssertEqual(try handoff.code(from: XCTUnwrap(URL(string: "jaz://teleport/callback\(query)"))), verifier)
        for value in [
            "other://teleport/callback\(query)", "jaz://other/callback\(query)",
            "jaz://teleport/other\(query)", "jaz://user@teleport/callback\(query)",
            "jaz://teleport:443/callback\(query)", "jaz://teleport/callback\(query)#fragment",
            "jaz://teleport/callback\(query)&state=\(verifier)",
            "jaz://teleport/callback\(query)&code=\(verifier)",
            "jaz://teleport/callback?state=wrong&code=\(verifier)",
            "jaz://teleport/callback?state=\(verifier)&code=short"
        ] {
            XCTAssertThrowsError(try handoff.code(from: XCTUnwrap(URL(string: value))), value)
        }
    }

    func testHandoffRejectsInsecureOrAmbiguousOrigins() throws {
        for value in ["http://custom.example.org", "https://user@custom.example.org", "https://custom.example.org/path", "https://custom.example.org?query=value", "https://custom.example.org#fragment"] {
            XCTAssertThrowsError(try TeleportHandoff(origin: XCTUnwrap(URL(string: value))))
        }
    }

    func testAttemptsUseIndependentRandomProofsAndState() throws {
        let origin = try XCTUnwrap(URL(string: "https://custom.example.org"))
        let first = try TeleportHandoff(origin: origin)
        let second = try TeleportHandoff(origin: origin)
        XCTAssertEqual(first.verifier.count, 43)
        XCTAssertEqual(first.state.count, 43)
        XCTAssertNotEqual(first.verifier, first.state)
        XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertNotEqual(first.state, second.state)
    }

    func testHandoffExchangesCodeAndVerifiesOnlyApplicationCookies() async throws {
        let fixture = HandoffURLProtocol.Fixture()
        let session = makeSession(fixture)
        defer { session.invalidateAndCancel() }
        let origin = try XCTUnwrap(URL(string: "https://custom.example.org"))
        let handoff = try TeleportHandoff(origin: origin, verifier: verifier, state: verifier)
        try await handoff.checkSupport(using: session)
        let callback = try XCTUnwrap(URL(string: "jaz://teleport/callback?state=\(verifier)&code=\(verifier)"))
        let cookies = try await handoff.redeem(callback, using: session)
        XCTAssertEqual(Set(cookies.map(\.name)), ["__Host-grv_app_session", "__Host-grv_app_session_subject"])
        XCTAssertTrue(cookies.allSatisfy { $0.domain == "custom.example.org" && $0.isSecure && $0.path == "/" })
        let requests = fixture.requests
        XCTAssertEqual(requests.map { $0.url?.path }, ["/.well-known/jaz-teleport-auth", "/_jaz/teleport/token", "/health"])
        let token = requests[1]
        XCTAssertEqual(token.httpMethod, "POST")
        let payload = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(token.httpBody))
        XCTAssertEqual(payload, ["code": verifier, "code_verifier": verifier])
        XCTAssertNil(token.value(forHTTPHeaderField: "Cookie"))
        let health = requests[2]
        let cookieHeader = try XCTUnwrap(health.value(forHTTPHeaderField: "Cookie"))
        XCTAssertTrue(cookieHeader.contains("__Host-grv_app_session=synthetic-session"))
        XCTAssertFalse(cookieHeader.contains("proxy-secret"))
        XCTAssertNil(health.value(forHTTPHeaderField: "Authorization"))
    }

    func testUnsupportedServerAndExpiredSessionCannotCompleteHandoff() async throws {
        let origin = try XCTUnwrap(URL(string: "https://custom.example.org"))
        let handoff = try TeleportHandoff(origin: origin, verifier: verifier, state: verifier)
        for path in ["/.well-known/jaz-teleport-auth", "/health"] {
            let fixture = HandoffURLProtocol.Fixture(failingPath: path)
            let session = makeSession(fixture)
            defer { session.invalidateAndCancel() }
            do {
                if path == "/health" {
                    let callback = try XCTUnwrap(URL(string: "jaz://teleport/callback?state=\(verifier)&code=\(verifier)"))
                    _ = try await handoff.redeem(callback, using: session)
                } else {
                    try await handoff.checkSupport(using: session)
                }
                XCTFail("Rejected server/session accepted")
            } catch { XCTAssertTrue(error is TeleportHandoff.Failure) }
        }
    }

    private func makeSession(_ fixture: HandoffURLProtocol.Fixture) -> URLSession {
        HandoffURLProtocol.fixture = fixture
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [HandoffURLProtocol.self]
        return URLSession(configuration: config, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
    }
}

nonisolated private final class HandoffURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var fixture = Fixture()

    final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private var captured: [URLRequest] = []
        let failingPath: String?
        init(failingPath: String? = nil) { self.failingPath = failingPath }
        var requests: [URLRequest] { lock.withLock { captured } }
        func append(_ request: URLRequest) { lock.withLock { captured.append(request) } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let fixture = Self.fixture
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            recorded.httpBody = data
        }
        fixture.append(recorded)
        let url = request.url!
        let body: String
        switch url.path {
        case "/.well-known/jaz-teleport-auth": body = "{\"version\":1}"
        case "/_jaz/teleport/token": body = "{\"__Host-grv_app_session\":\"synthetic-session\",\"__Host-grv_app_session_subject\":\"synthetic-subject\",\"__Host-grv_session\":\"proxy-secret\"}"
        default: body = "{\"ok\":true}"
        }
        let response = HTTPURLResponse(url: url, statusCode: fixture.failingPath == url.path ? 401 : 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
