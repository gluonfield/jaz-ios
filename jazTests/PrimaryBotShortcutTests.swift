import XCTest
@testable import jaz

@MainActor
final class PrimaryBotShortcutTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var endpoint = ""
    private var services: AppServices?

    override func setUpWithError() throws {
        let id = UUID().uuidString.lowercased()
        suiteName = "PrimaryBotShortcutTests.\(id)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        endpoint = "https://\(id).shortcut.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShortcutURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        await services?.connection.finishSavedConnectionVerification()
        session.invalidateAndCancel()
        ShortcutURLProtocol.handler = nil
        BackendSettings(defaults: defaults).setToken(nil, for: endpoint)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testColdLocalShortcutRestoresAnonymousConnectionAndSendsOnlyToPrimaryBot() async throws {
        var paths: [String] = []
        ShortcutURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            switch path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/sessions/primary/agent/input":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body, ["message": "Take a note."])
                return (204, Data())
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        XCTAssertEqual(services.connection.status, .checking)
        _ = try await intent("  Take a note.\n", in: services).perform()
        XCTAssertEqual(services.connection.status, .connected)
        XCTAssertEqual(paths, ["/health", "/v1/bots", "/v1/sessions/primary/agent/input"])
        XCTAssertNil(services.navigation.route)
    }

    func testColdCloudShortcutUsesSavedCredentialAndQueuesWithoutStreaming() async throws {
        var writes = 0
        ShortcutURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            switch request.url?.path {
            case "/v1/auth/me":
                return (200, Data(#"{"role":"member"}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/primary/steer":
                writes += 1
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body["text"], "Take a note.")
                XCTAssertEqual(body["mode"], "queue")
                XCTAssertNotNil(body["client_request_id"].flatMap(UUID.init(uuidString:)))
                return (202, Data(#"{"action":"queued","queued":true}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .cloud, token: "fixture")
        _ = try await intent("Take a note.", in: services).perform()
        XCTAssertEqual(writes, 1)
        XCTAssertNil(services.navigation.route)
    }

    func testBlankDictationAndMissingPrimaryBotNeverWrite() async throws {
        var lookups = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                lookups += 1
                return (200, Data(#"{"bots":[]}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        await assertFailure(" \n", in: services, message: "Enter or dictate a message to send.")
        XCTAssertEqual(lookups, 0)
        await assertFailure("A note", in: services, message: "This Jaz workspace has no primary bot.")
        XCTAssertEqual(lookups, 1)
    }

    func testCloudViewerCannotSendFromAShortcut() async {
        ShortcutURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/me")
            return (200, Data(#"{"role":"viewer"}"#.utf8))
        }
        let viewer = coldLaunch(mode: .cloud, token: "fixture", role: "viewer")
        await assertFailure("A note", in: viewer, message: ConnectionStore.viewerReadOnlyMessage)
    }

    func testBackendRejectionDoesNotReportSentOrRetry() async {
        var writes = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/sessions/primary/agent/input":
                writes += 1
                return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let local = coldLaunch(mode: .local)
        await assertFailure("A note", in: local, message: "Backend unavailable")
        XCTAssertEqual(writes, 1)
    }

    func testSigningOutWhileResolvingPrimaryBotPreventsSend() async throws {
        let lookup = expectation(description: "Primary bot lookup started")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                lookup.fulfill()
                for await _ in release {}
                return (200, Self.bots)
            case "/v1/mobile/push" where request.httpMethod == "DELETE":
                return (204, Data())
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        let send = Task {
            await assertFailure("A note", in: services, message: "The Jaz connection changed. Run the shortcut again.")
        }
        await fulfillment(of: [lookup], timeout: 3)
        await services.signOut().value
        continuation.finish()
        await send.value
    }

    private static let bots = Data(#"""
    {"bots":[
      {"id":"other","name":"Other","kind":"bot","main":false,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"},
      {"id":"primary","name":"Primary fixture","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"}
    ]}
    """#.utf8)

    private func coldLaunch(mode: ServerMode, token: String? = nil, role: String? = nil) -> AppServices {
        let settings = BackendSettings(defaults: defaults)
        settings.setBaseURL(endpoint)
        settings.setToken(token, for: endpoint)
        settings.upsertEndpoint(url: endpoint, mode: mode, userRole: role)
        let services = AppServices(defaults: defaults, session: session)
        self.services = services
        return services
    }

    private func intent(_ text: String, in services: AppServices) -> SendToPrimaryBotIntent {
        SendToPrimaryBotIntent(message: text, connection: services.connection)
    }

    private func assertFailure(_ text: String, in services: AppServices, message: String) async {
        do {
            _ = try await intent(text, in: services).perform()
            XCTFail("Shortcut should fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, message)
        }
    }
}

private final class ShortcutURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor override class func response(to request: URLRequest) async throws -> (Int, Data) {
        try await XCTUnwrap(handler)(request)
    }
}
