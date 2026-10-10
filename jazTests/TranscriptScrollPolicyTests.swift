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
}
