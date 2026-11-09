import XCTest
@testable import jaz

final class LiveVoiceStageTests: XCTestCase {
    private let phone = LiveVoiceStage(bounds: CGSize(width: 402, height: 640))

    func testFaceFollowsTheFingerPointForPointAndStopsAtEachEnd() {
        let rest = phone.faceCenter(at: 0)
        for drag in stride(from: CGFloat(0), through: travel, by: 37) {
            let moved = phone.faceCenter(at: phone.progress(chatShown: false, drag: drag))
            XCTAssertEqual(moved.y - rest.y, drag, accuracy: 0.001)
        }
        XCTAssertEqual(phone.progress(chatShown: false, drag: -80), 0)
        XCTAssertEqual(phone.progress(chatShown: false, drag: travel + 80), 1)
        XCTAssertEqual(phone.progress(chatShown: true, drag: 80), 1)
        XCTAssertEqual(phone.progress(chatShown: true, drag: -travel - 80), 0)
    }

    func testFaceShrinksContinuouslyFromVoiceSizeToChatSize() {
        XCTAssertEqual(phone.faceSize(at: 0), phone.voiceFaceSize)
        XCTAssertEqual(phone.faceSize(at: 1), LiveVoiceStage.chatFaceSize)
        XCTAssertEqual(phone.faceSize(at: 0.5), (phone.voiceFaceSize + LiveVoiceStage.chatFaceSize) / 2, accuracy: 0.001)
    }

    func testLiveTextClearsBeforeTheChatFadesIn() {
        for step in 0...30 {
            let progress = CGFloat(step) / 30
            XCTAssertEqual(min(phone.liveTextOpacity(at: progress), phone.chatOpacity(at: progress)), 0)
        }
        XCTAssertEqual(phone.liveTextOpacity(at: 0), 1)
        XCTAssertEqual(phone.chatOpacity(at: 1), 1)
    }

    private var travel: CGFloat {
        phone.faceCenter(at: 1).y - phone.faceCenter(at: 0).y
    }

    private func release(chatShown: Bool = false, drag: CGFloat = 0, predicted: CGFloat, velocity: CGFloat = 0, stillFor: TimeInterval = 0) -> (toChat: Bool, velocity: Double) {
        phone.release(chatShown: chatShown, drag: drag, predictedDrag: predicted, fingerVelocity: velocity, stillFor: stillFor)
    }

    func testAMovingFingerThrowsTheFaceToThePredictedEnd() {
        XCTAssertFalse(release(predicted: travel * 0.4).toChat)
        XCTAssertTrue(release(predicted: travel * 0.6).toChat)
        XCTAssertTrue(release(chatShown: true, predicted: -travel * 0.4).toChat)
        XCTAssertFalse(release(chatShown: true, predicted: -travel * 0.6).toChat)
    }

    func testAFingerThatStoppedLeavesTheFaceToTheNearerEnd() {
        let stopped = release(drag: travel * 0.41, predicted: travel * 0.9, velocity: travel * 2, stillFor: 0.25)
        XCTAssertFalse(stopped.toChat)
        XCTAssertEqual(stopped.velocity, 0)
        XCTAssertTrue(release(drag: travel * 0.6, predicted: travel * 0.6, stillFor: 0.25).toChat)
    }

    func testSettlingCarriesTheFingerSpeedAndNeverPullsBackwards() {
        XCTAssertEqual(release(drag: travel * 0.5, predicted: travel, velocity: travel).velocity, 2, accuracy: 0.001)
        XCTAssertEqual(release(chatShown: true, drag: -travel * 0.5, predicted: -travel, velocity: -travel).velocity, 2, accuracy: 0.001)
        XCTAssertEqual(release(drag: travel * 0.5, predicted: travel, velocity: -travel).velocity, 0)
        XCTAssertEqual(release(chatShown: true, drag: 0, predicted: travel, velocity: travel).velocity, 0)
    }

    func testFaceAndLiveTextStayInsideEveryLayout() {
        for bounds in [
            CGSize(width: 320, height: 420),
            CGSize(width: 402, height: 640),
            CGSize(width: 1024, height: 420),
            CGSize(width: 800, height: 240),
            CGSize(width: 800, height: 120),
        ] {
            let stage = LiveVoiceStage(bounds: bounds)
            let area = CGRect(origin: .zero, size: bounds)
            for progress in [CGFloat(0), 0.5, 1] {
                let size = stage.faceSize(at: progress)
                let center = stage.faceCenter(at: progress)
                let face = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
                XCTAssertTrue(area.contains(face), "\(face) outside \(bounds)")
            }
            XCTAssertTrue(area.insetBy(dx: -0.5, dy: -0.5).contains(stage.panel), "\(stage.panel) outside \(bounds)")
            XCTAssertFalse(stage.panel.intersects(stage.restingFace), "\(stage.panel) overlaps the face in \(bounds)")
        }
    }

    func testEveryTurnOfTheCallStaysInTheConversation() {
        let history = [LiveVoiceChatLine(id: "1", isUser: true, text: "Earlier")]
        let lines = LiveVoiceChatLine.conversation(
            history: history,
            messages: [
                LiveVoiceMessage(id: "2", callID: "call", role: "user", text: "Status?", at: "2026-11-09T09:00:00Z"),
                LiveVoiceMessage(id: "3", callID: "call", role: "assistant", text: "On track.", at: "2026-11-09T09:00:01Z"),
            ]
        )
        XCTAssertEqual(lines.map(\.text), ["Earlier", "Status?", "On track."])
        XCTAssertEqual(lines.map(\.isUser), [true, true, false])
    }
}

private extension LiveVoiceStage {
    var restingFace: CGRect {
        let center = faceCenter(at: 0)
        return CGRect(x: center.x - voiceFaceSize / 2, y: center.y - voiceFaceSize / 2, width: voiceFaceSize, height: voiceFaceSize)
    }
}
