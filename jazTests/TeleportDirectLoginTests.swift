import CryptoKit
import XCTest
@testable import jaz

final class TeleportDirectLoginTests: XCTestCase {
    @MainActor
    func testDiscoveryFailureStopsLoadingAndRetryShowsTheLoginForm() async throws {
        DirectProtocol.requests = []
        DirectProtocol.fail = "/health"
        let challenge = TeleportAuthentication.Challenge(origin: URL(string: "https://app.example.org")!)
        let view = TeleportLoginView(challenge: challenge, makeDiscoverySession: makeSession)
        let (window, _) = try showInWindow(view, size: CGSize(width: 402, height: 874))
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
            DirectProtocol.fail = nil
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        let failureScreen = try await recognizedText(in: window, showing: "Retry")
        XCTAssertTrue(failureScreen.contains("Retry"))
        XCTAssertFalse(failureScreen.contains("Finding Teleport"))

        DirectProtocol.fail = nil
        let retried = await window.activate("Retry")
        XCTAssertTrue(retried)
        let found = await layoutSettles(window) { window.containsAccessibilityElement("Teleport username") }
        XCTAssertTrue(found, "Successful retry should show the login form")
        XCTAssertEqual(DirectProtocol.requests.map { $0.url?.path }, ["/health", "/health"])
    }

    func testEnvelopeAuthenticatesCiphertextAndRejectsWrongKey() throws {
        let envelope = TeleportBrowserEnvelope()
        let response = try seal(["browser_mfa_webauthn_response": ["id": "credential", "type": "public-key"]], key: envelope.key)
        let object = try JSONSerialization.jsonObject(with: envelope.assertion(from: response)) as? [String: String]
        XCTAssertEqual(object?["id"], "credential")
        XCTAssertThrowsError(try TeleportBrowserEnvelope().assertion(from: response))
        XCTAssertThrowsError(try envelope.assertion(from: "{\"ciphertext\":\"AA==\",\"nonce\":\"AA==\"}"))
        XCTAssertThrowsError(try envelope.assertion(from: seal(["unexpected": "value"], key: envelope.key)))
        XCTAssertEqual(envelope.secret.count, 64)
    }

    func testDirectFlowUsesOnlyTeleportAndScopesCredentials() async throws {
        DirectProtocol.requests = []
        DirectProtocol.fail = nil
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let login = try await TeleportDirectLogin.discover(origin: URL(string: "https://app.example.org")!, session: session)
        XCTAssertEqual(login.proxy.absoluteString, "https://proxy.example.org")
        let callback = URL(string: "http://127.0.0.1:49152/callback?secret_key=synthetic")!
        let browser = try await login.begin(user: "alice", password: "synthetic-password", callback: callback, session: session)
        XCTAssertEqual(browser.absoluteString, "https://proxy.example.org/web/mfa/browser/00000000-0000-0000-0000-000000000001")
        let cookies = try await login.finish(user: "alice", assertion: Data("{\"id\":\"assertion\"}".utf8), session: session)
        XCTAssertEqual(Set(cookies.map(\.name)), ["__Host-grv_app_session", "__Host-grv_app_session_subject"])
        XCTAssertTrue(cookies.allSatisfy { $0.domain == "app.example.org" && $0.isSecure })
        let requests = DirectProtocol.requests
        XCTAssertEqual(requests.map { $0.url!.path }, ["/health", "/webapi/mfa/login/begin", "/webapi/mfa/login/finishsession", "/webapi/sessions/app", "/health"])
        let begin = try JSONSerialization.jsonObject(with: requests[1].httpBody!) as! [String: String]
        XCTAssertEqual(begin["browser_mfa_tsh_redirect_url"], callback.absoluteString)
        XCTAssertEqual(begin["pass"], "synthetic-password")
        XCTAssertFalse(String(data: requests[2].httpBody!, encoding: .utf8)!.contains("synthetic-password"))
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token")
        XCTAssertNil(requests[4].value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(requests[4].httpShouldHandleCookies)
        XCTAssertTrue(requests[4].value(forHTTPHeaderField: "Cookie")!.contains("__Host-grv_app_session=synthetic-app"))
    }

    func testFailedLoginCannotProceedToApplication() async throws {
        DirectProtocol.requests = []
        DirectProtocol.fail = "/webapi/mfa/login/finishsession"
        let session = makeSession()
        defer { session.invalidateAndCancel(); DirectProtocol.fail = nil }
        let login = TeleportDirectLogin(origin: URL(string: "https://app.example.org")!, proxy: URL(string: "https://proxy.example.org")!)
        do {
            _ = try await login.finish(user: "alice", assertion: Data("{}".utf8), session: session)
            XCTFail("Rejected authentication accepted")
        } catch { XCTAssertTrue(error is TeleportDirectLogin.Failure) }
        XCTAssertEqual(DirectProtocol.requests.count, 1)
    }

    @MainActor
    func testLoopbackAcceptsOnlyAuthenticatedResponseAndIsOneUse() async throws {
        let listener = try TeleportLoopback()
        defer { listener.stop() }
        let callback = try await listener.start()
        XCTAssertEqual(callback.host, "127.0.0.1")
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)!
        let hex = parts.queryItems!.first!.value!
        var bytes = Data()
        for i in stride(from: 0, to: hex.count, by: 2) {
            let start = hex.index(hex.startIndex, offsetBy: i)
            bytes.append(UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!)
        }
        let response = try seal(["browser_mfa_webauthn_response": ["id": "credential"]], key: SymmetricKey(data: bytes))
        var url = parts
        url.queryItems = [URLQueryItem(name: "response", value: response)]
        let session = TeleportDirectLogin.makeSession()
        defer { session.invalidateAndCancel() }
        let (_, result) = try await session.data(from: url.url!)
        let http = try XCTUnwrap(result as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 302)
        let completion = try XCTUnwrap(URL(string: http.value(forHTTPHeaderField: "Location")!))
        let object = try JSONSerialization.jsonObject(with: listener.verify(completion)) as? [String: String]
        XCTAssertEqual(object?["id"], "credential")
        XCTAssertThrowsError(try listener.verify(URL(string: "jaz://teleport/callback?state=wrong")!))
        let (_, replay) = try await session.data(from: url.url!)
        XCTAssertEqual((replay as? HTTPURLResponse)?.statusCode, 400)
    }

    private func seal(_ value: [String: Any], key: SymmetricKey) throws -> String {
        let box = try AES.GCM.seal(JSONSerialization.data(withJSONObject: value), using: key)
        let data = try JSONSerialization.data(withJSONObject: ["ciphertext": (box.ciphertext + box.tag).base64EncodedString(), "nonce": Data(box.nonce).base64EncodedString()])
        return String(data: data, encoding: .utf8)!
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectProtocol.self]
        return URLSession(configuration: config, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
    }
}

nonisolated private final class DirectProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var fail: String?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
            recorded.httpBody = data
        }
        Self.requests.append(recorded)
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = "{}"
        switch request.url!.path {
        case "/health":
            if request.value(forHTTPHeaderField: "Cookie") == nil {
                status = 302
                headers["Location"] = "https://proxy.example.org/web/launch/app.example.org?path=%2Fhealth"
            } else { body = "{\"ok\":true}" }
        case "/webapi/mfa/login/begin": body = "{\"browser_challenge\":{\"requestId\":\"00000000-0000-0000-0000-000000000001\"}}"
        case "/webapi/mfa/login/finishsession": body = "{\"token\":\"synthetic-token\"}"
        case "/webapi/sessions/app": body = "{\"fqdn\":\"app.example.org\",\"cookie_value\":\"synthetic-app\",\"subject_cookie_value\":\"synthetic-subject\"}"
        default: status = 404
        }
        if Self.fail == request.url!.path { status = 403 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
