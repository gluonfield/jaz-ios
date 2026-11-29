import ActivityKit
import UserNotifications
import XCTest
@testable import jaz

@MainActor
final class SystemNotificationSoundTests: XCTestCase {
    func testVoiceFailureOmitsTheAlertInTheRunningTestHost() {
        XCTAssertNil(VoiceActivityController.failureAlert(message: "Disconnected"))
    }

    func testVoiceFailureUsesTheDefaultSoundInProduction() throws {
        let delivery = SystemNotificationDelivery.detect(in: [:])
        let alert = try XCTUnwrap(VoiceActivityController.failureAlert(message: "Disconnected", delivery: delivery))
        XCTAssertEqual(String(localized: alert.title), "Talk to Jaz")
        XCTAssertEqual(String(localized: alert.body), "Disconnected")
        XCTAssertEqual(alert.sound, .default)
    }

    func testForegroundNotificationsAreSilentOnlyUnderXCTest() {
        XCTAssertEqual(SystemNotificationDelivery.current.foregroundPresentationOptions, [.banner, .list])
        XCTAssertEqual(SystemNotificationDelivery.standard.foregroundPresentationOptions, [.banner, .list, .sound])
    }
}
