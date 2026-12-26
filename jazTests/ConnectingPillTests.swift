import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ConnectingPillTests: XCTestCase {
    private let suite = UUID().uuidString
    private var services: AppServices!
    private var window: UIWindow!
    private var offline = true

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        await services?.connection.signOut().value
        services?.connection.session?.invalidateAndCancel()
        PillTransport.handler = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        AccessibilityAutomation.restore()
    }

    func testLocalOfflineLaunchKeepsNavigationAndRecoversOnRetry() async throws {
        try await open(.local)
        XCTAssertEqual(services.connection.status, .connected)
        let pill = await window.accessibilityFrame(of: "Connecting", within: .seconds(2))
        let frame = try XCTUnwrap(pill)
        XCTAssertGreaterThan(frame.minY, window.safeAreaInsets.top)
        XCTAssertLessThan(frame.midY, window.safeAreaInsets.top + 90)
        XCTAssertEqual(frame.midX, window.bounds.midX, accuracy: 2)
        let button = await window.accessibilityFrame(of: "Back")
        let back = try XCTUnwrap(button)
        let plus = await window.accessibilityFrame(of: "Start new chat")
        XCTAssertFalse(frame.intersects(try XCTUnwrap(plus)))
        XCTAssertFalse(frame.intersects(back))
        let tapped = await SyntheticFinger.tap(CGPoint(x: back.midX, y: back.midY), in: window)
        XCTAssertTrue(tapped)
        let returned = await settles { self.services.navigation.route == nil }
        XCTAssertTrue(returned)
        XCTAssertTrue(window.containsAccessibilityElement("Connecting"))
        offline = false
        let recovered = await settles(within: .seconds(5)) { !self.window.containsAccessibilityElement("Connecting") }
        XCTAssertTrue(recovered)
    }

    func testCloudLossDebouncesFlapsAndHidesAfterSuccessfulRequest() async throws {
        offline = false
        try await open(.cloud)
        let ready = await settles { !self.services.sessions.isLoadingSessions }
        XCTAssertTrue(ready)
        offline = true
        await services.sessions.refreshSessions()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(window.containsAccessibilityElement("Connecting"))
        offline = false
        await services.sessions.refreshSessions()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(window.containsAccessibilityElement("Connecting"))

        offline = true
        await services.sessions.refreshSessions()
        let pill = await window.accessibilityFrame(of: "Connecting", within: .seconds(2))
        XCTAssertNotNil(pill)
        offline = false
        await services.sessions.refreshSessions()
        try await Task.sleep(for: .milliseconds(100))
        offline = true
        await services.sessions.refreshSessions()
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(window.containsAccessibilityElement("Connecting"))
        offline = false
        await services.sessions.refreshSessions()
        let recovered = await settles { !self.window.containsAccessibilityElement("Connecting") }
        XCTAssertTrue(recovered)
    }

    func testCloudOfflineLaunchStopsRetryingWhenSignedOut() async throws {
        try await open(.cloud)
        let pill = await window.accessibilityFrame(of: "Connecting", within: .seconds(2))
        XCTAssertNotNil(pill)
        await services.connection.signOut().value
        offline = false
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(window.containsAccessibilityElement("Connecting"))
        XCTAssertEqual(services.connection.status, .disconnected)
        XCTAssertNil(services.connection.repository)
    }

    func testAnonymousLocalRelaunchRetriesUntilItCanOpen() async throws {
        try await open(.local, token: nil)
        let pill = await window.accessibilityFrame(of: "Connecting", within: .seconds(2))
        XCTAssertNotNil(pill)
        offline = false
        let opened = await settles(within: .seconds(5)) {
            self.services.connection.status == .connected && !self.window.containsAccessibilityElement("Connecting")
        }
        XCTAssertTrue(opened)
    }

    func testPublicHealthSuccessDoesNotCancelSavedCloudLoginVerification() async throws {
        var checks = 0
        try configure(.cloud) { request in
            if request.url?.path == "/v1/auth/me" {
                checks += 1
                if checks == 1 { throw URLError(.cannotConnectToHost) }
                return (401, Data())
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        try showWorkspace()
        let store = services.connection
        await store.finishSavedConnectionVerification()
        _ = try await store.repository?.health()
        let rejected = await settles {
            if case .failed = store.status { return true }
            return false
        }
        XCTAssertTrue(rejected)
        XCTAssertEqual(checks, 2)
        XCTAssertNil(store.repository)
    }

    func testForegroundDiscoveryTracksLossAndRecoveryWithUnchangedCapabilities() async throws {
        var online = true
        try configure(.cloud) { request in
            guard online else { throw URLError(.notConnectedToInternet) }
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Data(#"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{}}"#.utf8))
            case "/v1/auth/me":
                return (200, Data(#"{"user_id":"user-1","role":"member"}"#.utf8))
            default:
                return (204, Data())
            }
        }
        let store = services.connection
        XCTAssertTrue(store.isConnecting)
        await store.finishSavedConnectionVerification()
        XCTAssertFalse(store.isConnecting)
        online = false
        await store.handleDidBecomeActive()
        XCTAssertTrue(store.isConnecting)
        online = true
        await store.handleDidBecomeActive()
        XCTAssertFalse(store.isConnecting)
    }

    func testLateTimeoutCannotUndoNewerSuccessIncludingWhenOpeningAStream() async throws {
        for stream in [false, true] {
            let gate = ResponseGate()
            try configure(.local) { request in
                if let path = request.url?.path, path == "/slow" || path.hasSuffix("/events") {
                    await gate.wait()
                    throw URLError(.timedOut)
                }
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            }
            let store = services.connection
            await store.finishSavedConnectionVerification()
            let repository = try XCTUnwrap(store.repository)
            let slow = Task {
                if stream {
                    for try await _ in repository.streamEvents(sessionID: "chat", afterSeq: nil) {}
                } else {
                    _ = try await repository.client.getData("/slow")
                }
            }
            let started = await settles { gate.started }
            XCTAssertTrue(started)
            _ = try await repository.health()
            gate.release()
            do {
                try await slow.value
                XCTFail("Expected a timeout")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .timedOut)
            }
            XCTAssertFalse(store.isConnecting, "stream = \(stream)")
            await store.signOut().value
            store.session?.invalidateAndCancel()
        }
    }

    func testLossOfAnOpenStreamCountsEvenAfterANewerRequestSucceeded() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            EventStreamURLProtocol.close()
            session.invalidateAndCancel()
        }
        let client = APIClient(baseURL: "https://stream.invalid", token: "", session: session)
        var events = client.streamGet("/events", as: Int.self).makeAsyncIterator()
        let opened = await settles { EventStreamURLProtocol.isOpen }
        guard opened else { return XCTFail("Stream did not open") }
        EventStreamURLProtocol.send("1")
        let event = try await events.next()
        XCTAssertEqual(event, 1)
        _ = try await client.getData("/health")
        XCTAssertFalse(client.reachability.waitingForServer)
        EventStreamURLProtocol.close(throwing: URLError(.networkConnectionLost))
        do {
            _ = try await events.next()
            XCTFail("Expected the open stream to fail")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
        }
        XCTAssertTrue(client.reachability.waitingForServer)
    }

    func testOnlyActiveServerTransportFailuresTriggerReconnection() async throws {
        try configure(.local) { request in
            switch request.url?.path {
            case "/cancelled": throw URLError(.cancelled)
            case "/missing": return (404, Data())
            case "/gateway": return (503, Data())
            case "/v1/threads/chat/events": throw URLError(.networkConnectionLost)
            case "/.well-known/jaz-server":
                return (200, Data(#"{"ok":true,"mode":"local","auth":"none"}"#.utf8))
            default:
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            }
        }
        let store = services.connection
        await store.finishSavedConnectionVerification()
        let repository = try XCTUnwrap(store.repository)
        let client = repository.client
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
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
            XCTAssertTrue(store.isConnecting)
        }
        await store.signOut().value
        let error = await store.connect(rawURL: "https://\(UUID().uuidString.lowercased()).invalid")
        XCTAssertNil(error)
        _ = try await repository.health()
        _ = try? await client.getData("/gateway")
        XCTAssertFalse(store.isConnecting)
    }

    private func configure(
        _ mode: ServerMode,
        token: String? = "saved",
        handler: @escaping (URLRequest) async throws -> (Int, Data)
    ) throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = BackendSettings(defaults: defaults)
        let target = "https://\(suite.lowercased()).invalid"
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, mode: mode)
        settings.setToken(token, for: target)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PillTransport.self]
        PillTransport.handler = handler
        services = AppServices(defaults: defaults, session: URLSession(configuration: configuration))
    }

    private func open(_ mode: ServerMode, token: String? = "saved") async throws {
        try configure(mode, token: token) { [weak self] request in
            guard self?.offline == false else { throw URLError(.cannotConnectToHost) }
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/healthz":
                return (200, Data(#"{"ok":true}"#.utf8))
            case "/v1/auth/me":
                return (200, Data(#"{"user_id":"user-1","role":"member"}"#.utf8))
            case "/v1/threads":
                return (200, Data(#"{"threads":[]}"#.utf8))
            default:
                return (404, Data())
            }
        }
        try showWorkspace()
        await services.connection.finishSavedConnectionVerification()
    }

    private func showWorkspace() throws {
        services.navigation.showAllThreads()
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        window = try showInWindow(
            RootView()
                .environment(services: services)
                .environment(\.scenePhase, .active)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15))
        ).window
    }
}

private final class PillTransport: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor
    override class func response(to request: URLRequest) async throws -> (Int, Data) {
        try await XCTUnwrap(handler)(request)
    }
}
