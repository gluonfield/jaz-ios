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
        let alert = try XCTUnwrap(VoiceActivityController.failureAlert(message: "Disconnected", in: [:]))
        XCTAssertEqual(String(localized: alert.title), "Talk to Jaz")
        XCTAssertEqual(String(localized: alert.body), "Disconnected")
        XCTAssertEqual(alert.sound, .default)
    }

    func testForegroundNotificationsAreSilentOnlyUnderXCTest() {
        XCTAssertEqual(SystemNotificationSound.foregroundPresentationOptions(), [.banner, .list])
        XCTAssertEqual(SystemNotificationSound.foregroundPresentationOptions(in: [:]), [.banner, .list, .sound])
    }
}
