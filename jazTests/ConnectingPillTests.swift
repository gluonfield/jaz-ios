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

    private func open(_ mode: ServerMode, token: String? = "saved") async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = BackendSettings(defaults: defaults)
        let target = "https://\(suite.lowercased()).invalid"
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, mode: mode)
        settings.setToken(token, for: target)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PillTransport.self]
        PillTransport.handler = { [weak self] request in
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
        services = AppServices(defaults: defaults, session: URLSession(configuration: configuration))
        services.navigation.showAllThreads()
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        window = try showInWindow(
            RootView()
                .environment(services: services)
                .environment(\.scenePhase, .active)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15))
        ).window
        await services.connection.finishSavedConnectionVerification()
    }
}

private final class PillTransport: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor
    override class func response(to request: URLRequest) async throws -> (Int, Data) {
        try await XCTUnwrap(handler)(request)
    }
}
