import ActivityKit
import XCTest
@testable import jaz

@MainActor
final class VoiceActivityControllerTests: XCTestCase {
    func testConnectingAlertIsSilentInProductionAndOmittedUnderXCTest() throws {
        XCTAssertNil(VoiceActivityController.connectingAlert(title: "Prime"))

        let delivery = SystemNotificationDelivery.detect(in: [:])
        let alert = try XCTUnwrap(VoiceActivityController.connectingAlert(title: "Prime", delivery: delivery))
        XCTAssertEqual(String(localized: alert.title), "Prime")
        XCTAssertEqual(String(localized: alert.body), "Connecting")
        XCTAssertEqual(alert.sound, .named(VoiceActivityController.connectingAlertSoundName))

        let bundle = Bundle(for: VoiceActivityController.self)
        let soundURL = bundle.url(forResource: "VoiceConnectingSilent", withExtension: "caf")
            ?? Bundle.main.url(forResource: "VoiceConnectingSilent", withExtension: "caf")
        XCTAssertNotNil(soundURL, "Silent connecting alert sound must be bundled so iOS does not fall back to the default ding")
    }

    func testConnectingKeepsExpandedUntilListeningAndSupportsReconnectingIndicator() async throws {
        var updates: [(state: ConversationActivity.ContentState, hasAlert: Bool)] = []
        var endedCount = 0

        let controller = VoiceActivityController(
            onCommand: { _ in },
            onDismissed: {},
            connectingRefreshInterval: .milliseconds(30),
            notificationDelivery: SystemNotificationDelivery.detect(in: [:]),
            requestActivity: { _, initialState in
                VoiceActivityController.Handle(
                    id: "act-1",
                    initialState: initialState,
                    update: { content, alert in
                        updates.append((content.state, alert != nil))
                    },
                    end: { _, _ in
                        endedCount += 1
                    },
                    observeDismissal: { _ in nil }
                )
            }
        )
        controller.title = "Prime"
        controller.kind = "bot"

        try controller.start(sessionID: "prime")
        try await waitUntil {
            updates.filter { $0.state.status == .connecting && $0.hasAlert }.count >= 2
        }

        let connectingCountBeforeListening = updates.filter { $0.state.status == .connecting }.count
        controller.update(phase: .listening, muted: false, working: false, reconnecting: false)
        try await waitUntil {
            updates.last?.state.status == .listening
        }

        // Wait past multiple refresh intervals to confirm the connecting loop stopped cleanly.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(updates.filter { $0.state.status == .connecting }.count, connectingCountBeforeListening)
        let listening = try XCTUnwrap(updates.last)
        XCTAssertFalse(listening.hasAlert)
        XCTAssertNotNil(listening.state.startedAt)
        XCTAssertFalse(listening.state.status.showsLoadingIndicator)

        // Mid-call reconnect shows loading indicator on minimal/compact icon while preserving startedAt and controls.
        controller.update(phase: .listening, muted: false, working: false, reconnecting: true)
        try await waitUntil {
            updates.last?.state.status == .reconnecting
        }
        let reconnecting = try XCTUnwrap(updates.last)
        XCTAssertFalse(reconnecting.hasAlert)
        XCTAssertEqual(reconnecting.state.detail, "Reconnecting")
        XCTAssertEqual(reconnecting.state.startedAt, listening.state.startedAt)
        XCTAssertTrue(reconnecting.state.status.showsLoadingIndicator)
        XCTAssertTrue(reconnecting.state.status.canMute)
        XCTAssertTrue(reconnecting.state.status.canEnd)

        controller.end()
        try await waitUntil { endedCount == 1 }
    }

    func testEndingWhileConnectingStopsKeepExpandedLoop() async throws {
        var connectingAlerts = 0
        var endedCount = 0

        let controller = VoiceActivityController(
            onCommand: { _ in },
            onDismissed: {},
            connectingRefreshInterval: .milliseconds(30),
            notificationDelivery: SystemNotificationDelivery.detect(in: [:]),
            requestActivity: { _, initialState in
                VoiceActivityController.Handle(
                    id: "act-cancel",
                    initialState: initialState,
                    update: { content, alert in
                        if content.state.status == .connecting && alert != nil {
                            connectingAlerts += 1
                        }
                    },
                    end: { _, _ in
                        endedCount += 1
                    },
                    observeDismissal: { _ in nil }
                )
            }
        )
        controller.title = "Prime"

        try controller.start(sessionID: "prime")
        try await waitUntil { connectingAlerts >= 1 }
        controller.end()
        try await waitUntil { endedCount == 1 }

        let countAtEnd = connectingAlerts
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(connectingAlerts, countAtEnd)
    }

    func testContentStateLoadingIndicatorAndControlsAcrossStatuses() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let connecting = VoiceActivityController.contentState(phase: .connecting, muted: false, working: false, startedAt: nil)
        XCTAssertEqual(connecting?.status, .connecting)
        XCTAssertEqual(connecting?.detail, "Connecting")
        XCTAssertEqual(connecting?.status.showsLoadingIndicator, true)
        XCTAssertEqual(connecting?.status.canEnd, true)
        XCTAssertEqual(connecting?.status.canMute, false)

        let reconnecting = VoiceActivityController.contentState(phase: .listening, muted: false, working: false, reconnecting: true, startedAt: now)
        XCTAssertEqual(reconnecting?.status, .reconnecting)
        XCTAssertEqual(reconnecting?.status.showsLoadingIndicator, true)
        XCTAssertEqual(reconnecting?.status.canEnd, true)
        XCTAssertEqual(reconnecting?.status.canMute, true)
        XCTAssertEqual(reconnecting?.startedAt, now)

        let listening = VoiceActivityController.contentState(phase: .listening, muted: false, working: false, reconnecting: false, startedAt: now)
        XCTAssertEqual(listening?.status, .listening)
        XCTAssertEqual(listening?.status.showsLoadingIndicator, false)

        let mutedWhileReconnecting = VoiceActivityController.contentState(phase: .listening, muted: true, working: false, reconnecting: true, startedAt: now)
        XCTAssertEqual(mutedWhileReconnecting?.status, .muted)
        XCTAssertEqual(mutedWhileReconnecting?.status.showsLoadingIndicator, false)

        XCTAssertNil(VoiceActivityController.contentState(phase: .off, muted: false, working: false, startedAt: nil))
        XCTAssertNil(VoiceActivityController.contentState(phase: .error, muted: false, working: false, startedAt: nil))
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
