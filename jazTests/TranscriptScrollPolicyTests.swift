import SwiftUI
import XCTest
@testable import jaz

final class TranscriptScrollPolicyTests: XCTestCase {
    func testOpeningUsesNativeBottomSizeChangeAnchor() {
        let policy = TranscriptScrollPolicy()

        XCTAssertTrue(policy.isFollowing)
        XCTAssertEqual(policy.sizeChangeAnchor, .bottom)
    }

    func testUserScrollDisablesSizeChangeAnchoring() {
        var policy = TranscriptScrollPolicy()
        policy.stopFollowing()

        XCTAssertFalse(policy.isFollowing)
        XCTAssertNil(policy.sizeChangeAnchor)
    }

    func testUserOptOutStaysStickyUntilExplicitResume() {
        var policy = TranscriptScrollPolicy()
        policy.stopFollowing()

        XCTAssertNil(policy.sizeChangeAnchor)

        policy.resumeFollowing()

        XCTAssertTrue(policy.isFollowing)
        XCTAssertEqual(policy.sizeChangeAnchor, .bottom)
    }

    func testScrollingBackToTheBottomEdgeResumesFollowing() {
        var policy = TranscriptScrollPolicy()
        policy.stopFollowing()
        policy.userScrollSettled(atBottom: false)

        XCTAssertNil(policy.sizeChangeAnchor)

        policy.userScrollSettled(atBottom: true)

        XCTAssertEqual(policy.sizeChangeAnchor, .bottom)
    }

    func testResetRestoresOpeningPolicy() {
        var policy = TranscriptScrollPolicy()
        policy.stopFollowing()
        policy.reset()

        XCTAssertTrue(policy.isFollowing)
        XCTAssertEqual(policy.sizeChangeAnchor, .bottom)
    }

    func testViewportNearBottomMatchesExact80PointThreshold() {
        let threshold = TranscriptViewport.nearBottomThreshold
        XCTAssertEqual(threshold, 80)

        let atBottom = TranscriptViewport(height: 600, visibleBottom: 2_000, contentHeight: 2_000)
        XCTAssertTrue(atBottom.isNearBottom)

        let rightAtThreshold = TranscriptViewport(height: 600, visibleBottom: 1_920, contentHeight: 2_000)
        XCTAssertTrue(rightAtThreshold.isNearBottom)

        let scrolledPastThreshold = TranscriptViewport(height: 600, visibleBottom: 1_919, contentHeight: 2_000)
        XCTAssertFalse(scrolledPastThreshold.isNearBottom)

        let shortContent = TranscriptViewport(height: 600, visibleBottom: 600, contentHeight: 240)
        XCTAssertTrue(shortContent.isNearBottom)
    }

    @MainActor
    func testScrollToBottomResumesFollowing() {
        var policy = TranscriptScrollPolicy()
        var position = ScrollPosition(idType: String.self)
        policy.stopFollowing()
        XCTAssertFalse(policy.isFollowing)

        policy.scrollToBottom(position: &position, reduceMotion: true)

        XCTAssertTrue(policy.isFollowing)
        XCTAssertEqual(policy.sizeChangeAnchor, .bottom)
    }
}
