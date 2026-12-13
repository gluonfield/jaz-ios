import XCTest
@testable import jaz

final class ChatPolicyTests: XCTestCase {
    func testIdleSessionSuppressesStaleACPWorkButStillAllowsStop() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "idle",
            isACP: true,
            acpState: "running",
            updatedAt: .now,
            lastActivityAt: .now
        )

        XCTAssertFalse(policy.showsCurrentWork)
        XCTAssertTrue(policy.running)
        XCTAssertFalse(policy.allowsErrorRecovery)
    }

    func testFreshRunningSessionPresentsWorkAndAllowsStop() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "running",
            isACP: true,
            acpState: "running",
            updatedAt: .now,
            lastActivityAt: .now
        )

        XCTAssertTrue(policy.showsCurrentWork)
        XCTAssertTrue(policy.running)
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
        XCTAssertTrue(policy.running)
    }
}
