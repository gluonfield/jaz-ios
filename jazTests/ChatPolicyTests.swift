import XCTest
@testable import jaz

final class ChatPolicyTests: XCTestCase {
    func testIdleSessionDoesNotPresentStaleACPWorkButStillQueues() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "idle",
            isACP: true,
            acpState: "running",
            updatedAt: .now,
            lastActivityAt: .now
        )

        XCTAssertFalse(policy.showsCurrentWork)
        XCTAssertEqual(policy.messageDisposition, .queue)
        XCTAssertFalse(policy.allowsErrorRecovery)
    }

    func testFreshRunningSessionPresentsWorkAndQueues() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "running",
            isACP: true,
            acpState: "running",
            updatedAt: .now,
            lastActivityAt: .now
        )

        XCTAssertTrue(policy.showsCurrentWork)
        XCTAssertEqual(policy.messageDisposition, .queue)
    }

    func testLocalTurnAlwaysWinsOverRemoteMetadata() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: true,
            sessionStatus: "error",
            isACP: false,
            acpState: nil,
            updatedAt: nil,
            lastActivityAt: nil
        )

        XCTAssertTrue(policy.showsCurrentWork)
        XCTAssertEqual(policy.messageDisposition, .queue)
    }
}
