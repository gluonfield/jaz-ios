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

    func testATranscriptLeftShortOfItsEdgeByNewContentReturns() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now

        hold.observe(from: viewport(), to: viewport(contentHeight: 2_300), at: start)

        XCTAssertEqual(hold.reviewAt, start + TranscriptBottomHold.patience)
        XCTAssertFalse(hold.mustReturn(at: start + .milliseconds(100)))
        XCTAssertTrue(hold.mustReturn(at: start + TranscriptBottomHold.patience))
        XCTAssertNil(hold.reviewAt)
    }

    func testAnAnimationBringingTheTranscriptHomeIsLeftToFinish() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now
        let grown = viewport(contentHeight: 2_300)
        let moving = viewport(visibleBottom: 2_150, contentHeight: 2_300, offsetY: 1_550)
        hold.observe(from: viewport(), to: grown, at: start)

        hold.observe(from: grown, to: moving, at: start + .milliseconds(200))

        XCTAssertFalse(hold.mustReturn(at: start + TranscriptBottomHold.patience))
        XCTAssertEqual(hold.reviewAt, start + .milliseconds(200) + TranscriptBottomHold.patience)

        hold.observe(from: moving, to: viewport(visibleBottom: 2_300, contentHeight: 2_300, offsetY: 1_700), at: start + .milliseconds(300))

        XCTAssertNil(hold.reviewAt)
        XCTAssertFalse(hold.mustReturn(at: start + .seconds(1)))
    }

    func testAnOffsetCarriedUpOffTheEdgeIsTheReaders() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now
        let moved = viewport(visibleBottom: 1_700, offsetY: 1_100)
        let streamed = viewport(visibleBottom: 1_700, contentHeight: 2_040, offsetY: 1_100)

        hold.observe(from: viewport(), to: moved, at: start)
        // An answer streaming in meanwhile does not make the move anyone else's.
        hold.observe(from: moved, to: streamed, at: start + .milliseconds(16))

        XCTAssertFalse(hold.mustReturn(at: start + TranscriptBottomHold.patience))

        // Nothing that arrives afterwards takes it from where it was put.
        hold.observe(from: streamed, to: viewport(visibleBottom: 1_700, contentHeight: 2_300, offsetY: 1_100), at: start + .seconds(2))

        XCTAssertNil(hold.reviewAt)
    }

    func testAnOffsetShiftedBesideABarInsetReturns() {
        let start = ContinuousClock.now
        let shifted = viewport(visibleBottom: 1_850, offsetY: 1_250)
        let underBars = viewport(visibleBottom: 1_850, offsetY: 1_250, barInsets: 150)

        var offsetFirst = TranscriptBottomHold()
        offsetFirst.observe(from: viewport(), to: shifted, at: start)
        offsetFirst.observe(from: shifted, to: underBars, at: start + .milliseconds(16))
        XCTAssertTrue(offsetFirst.mustReturn(at: start + .milliseconds(16) + TranscriptBottomHold.patience))

        var insetFirst = TranscriptBottomHold()
        insetFirst.observe(from: viewport(), to: viewport(barInsets: 150), at: start)
        insetFirst.observe(from: viewport(barInsets: 150), to: underBars, at: start + .milliseconds(16))
        XCTAssertTrue(insetFirst.mustReturn(at: start + .milliseconds(16) + TranscriptBottomHold.patience))
    }

    func testATranscriptRestingWithinReachOfItsEdgeReturnsToIt() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now

        hold.observe(from: viewport(), to: viewport(visibleBottom: 1_999, offsetY: 1_399), at: start)

        XCTAssertTrue(hold.mustReturn(at: start + TranscriptBottomHold.patience))
    }

    func testAScrollThatEndedAwayFromTheBottomIsNotUndone() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now
        let reading = viewport(visibleBottom: 1_200, offsetY: 600)
        hold.scrolled(restingAtBottom: false)

        hold.observe(from: reading, to: viewport(visibleBottom: 1_200, contentHeight: 2_300, offsetY: 600), at: start)

        XCTAssertNil(hold.reviewAt)
        XCTAssertFalse(hold.mustReturn(at: start + .seconds(1)))
    }

    /// A jump stops the transcript following, and nothing takes it back.
    func testATranscriptThatStoppedFollowingIsNotDueALook() {
        var hold = TranscriptBottomHold()
        let start = ContinuousClock.now
        hold.observe(from: viewport(), to: viewport(contentHeight: 2_300), at: start)

        hold.followingChanged()

        XCTAssertNil(hold.reviewAt)
        XCTAssertFalse(hold.mustReturn(at: start + TranscriptBottomHold.patience))
    }

    private func viewport(
        visibleBottom: CGFloat = 2_000,
        contentHeight: CGFloat = 2_000,
        offsetY: CGFloat = 1_400,
        barInsets: CGFloat = 0
    ) -> TranscriptViewport {
        TranscriptViewport(height: 600, visibleBottom: visibleBottom, contentHeight: contentHeight, offsetY: offsetY, barInsets: barInsets)
    }
}
