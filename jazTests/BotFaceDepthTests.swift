import SwiftUI
import XCTest
@testable import jaz

/// A test's own gravity: it records whether the store has it running and
/// hands over the readings the test gives.
@MainActor
private final class StubGravitySensor: GravitySensor {
    private(set) var running = false
    private var deliver: (@MainActor (SIMD2<Double>) -> Void)?

    func start(_ deliver: @escaping @MainActor (SIMD2<Double>) -> Void) {
        running = true
        self.deliver = deliver
    }

    func stop() {
        running = false
        deliver = nil
    }

    func hold(_ gravity: SIMD2<Double>, readings: Int = 1) {
        for _ in 0..<readings {
            deliver?(gravity)
        }
    }
}

nonisolated private final class Count: @unchecked Sendable {
    var value = 0
}

@MainActor
final class BotFaceDepthTests: XCTestCase {
    // MARK: Thinking and its orbit

    func testAWorkingBotThatHasCalledNoToolIsThinkingAndAStillFaceLeavesItToADot() throws {
        let json = #"""
        {"bots":[
         {"id":"a","kind":"bot","name":"Thinker","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"running","thinking":true,"updated_at":"2026-11-28T10:00:00Z"},
         {"id":"b","kind":"bot","name":"Worker","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"running","updated_at":"2026-11-28T10:00:00Z"},
         {"id":"c","kind":"bot","name":"Asker","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"running","thinking":true,"waiting":true,"updated_at":"2026-11-28T10:00:00Z"},
         {"id":"d","kind":"bot","name":"Rested","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"idle","thinking":true,"updated_at":"2026-11-28T10:00:00Z"}
        ]}
        """#
        let bots = try XCTUnwrap(JSONDecoder().decode(BotsResponse.self, from: Data(json.utf8)).bots)

        XCTAssertEqual(bots.map(\.mood), [.thinking, .working, .waiting, .idle])
        XCTAssertEqual(bots.map { $0.indicator(faceMoves: true) }, [nil, nil, .waiting, nil])
        XCTAssertEqual(bots.map { $0.indicator(faceMoves: false) }, [.working, .working, .waiting, nil])
    }

    func testOnlyAThinkingFaceIsCircledAndItsDotsPassBehindOnTheFarSide() throws {
        let timing = FaceMotion.Timing(seed: 0, moodSince: 100, clip: nil)

        let thinking = FaceMotion.pose(timing, mood: .thinking, at: 101)
        XCTAssertEqual(thinking.dots.map(\.center), FaceMotion.orbitDots(at: 2.4).map(\.center), "The dots turn 2.4 radians a second, as the desktop's")
        XCTAssertEqual(thinking.tilt, sin(1.3) * 5, accuracy: 1e-9)
        for mood in [BotMood.idle, .working, .waiting, .failed, .away] {
            XCTAssertTrue(FaceMotion.pose(timing, mood: mood, at: 101).dots.isEmpty)
        }

        let near = FaceMotion.orbitDots(at: .pi / 2)[0]
        XCTAssertEqual(near.center.x, 50, accuracy: 1e-9)
        XCTAssertEqual(near.center.y, 70, accuracy: 1e-9)
        XCTAssertFalse(near.isBehind)
        let far = FaceMotion.orbitDots(at: -.pi / 2)[0]
        XCTAssertEqual(far.center.y, 34, accuracy: 1e-9)
        XCTAssertTrue(far.isBehind, "A dot crossing above the eyes goes behind the body")
        XCTAssertGreaterThan(near.radius, far.radius)
        let side = FaceMotion.orbitDots(at: 0)
        XCTAssertEqual(side[0].center.x, 112, accuracy: 1e-9, "The orbit reaches past the face")
        XCTAssertLessThan(side[0].center.x + side[0].radius, 100 + FaceMotion.orbitBleed, "and stays inside a moving face's canvas")
        XCTAssertEqual(side[0].radius, 4.5, accuracy: 1e-9, "The desktop's larger dot")
        XCTAssertEqual(side.count, 2)
    }

    func testALeantPhoneMovesEachLayerByItsOwnAmountAndTheFarDotAgainstTheNear() {
        var pose = FaceMotion.Pose.still(.open)
        pose.dots = FaceMotion.orbitDots(at: .pi / 2) + FaceMotion.orbitDots(at: -.pi / 2)
        let leant = pose.leant(SIMD2(1, -0.5))

        XCTAssertEqual(leant.light, CGSize(width: 10, height: -4))
        XCTAssertEqual(leant.lookX, 3, accuracy: 1e-9)
        XCTAssertEqual(leant.lookY, -1.2, accuracy: 1e-9)
        XCTAssertEqual(leant.dots[0].center.x - pose.dots[0].center.x, 5, accuracy: 1e-9, "The nearest dot goes with the lean")
        XCTAssertEqual(leant.dots[2].center.x - pose.dots[2].center.x, -5, accuracy: 1e-9, "and the farthest against it")
        XCTAssertEqual(pose.leant(.zero).dots.map(\.center), pose.dots.map(\.center))
    }

    func testStartingToThinkNodsAndFinishingCheers() {
        XCTAssertEqual(FaceMotion.clip(from: .idle, to: .thinking), .nod)
        XCTAssertNil(FaceMotion.clip(from: .thinking, to: .working), "Work under way does not nod again")
        XCTAssertNil(FaceMotion.clip(from: .working, to: .thinking))
        XCTAssertEqual(FaceMotion.clip(from: .thinking, to: .idle), .cheer)
    }

    func testTheLightMovesAgainstATurnOfTheHead() {
        // Seven seconds in, an idle face has turned to one side.
        let turned = FaceMotion.pose(FaceMotion.Timing(seed: 0, moodSince: 0, clip: nil), mood: .idle, at: 7)

        XCTAssertEqual(turned.yaw, 0.5, accuracy: 1e-9)
        XCTAssertEqual(turned.light.width, -5.5, accuracy: 1e-9)
    }

    // MARK: Tilt

    private func makeTilt(powerSaving: @escaping () -> Bool = { false }) -> (DeviceTilt, StubGravitySensor, NotificationCenter) {
        let sensor = StubGravitySensor()
        let notifications = NotificationCenter()
        let tilt = DeviceTilt(sensor: sensor, notifications: notifications, powerSaving: powerSaving)
        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        return (tilt, sensor, notifications)
    }

    /// Follows the tilt as a face on screen does, until the returned task is
    /// cancelled.
    private func follow(_ tilt: DeviceTilt, _ sensor: StubGravitySensor) async -> Task<Void, Never> {
        let task = Task {
            await tilt.follow()
        }
        for _ in 0..<100 where !sensor.running {
            await Task.yield()
        }
        return task
    }

    func testTheSensorsRunOnlyWhileAFaceFollowsAndTheAppIsInFront() async {
        let (tilt, sensor, notifications) = makeTilt()
        XCTAssertFalse(sensor.running, "No face on screen, no sensors")

        let first = await follow(tilt, sensor)
        let second = await follow(tilt, sensor)
        XCTAssertTrue(sensor.running)

        notifications.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(sensor.running, "They stop when the app leaves the front")
        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(sensor.running)

        first.cancel()
        await first.value
        XCTAssertTrue(sensor.running, "One face still follows")
        second.cancel()
        await second.value
        XCTAssertFalse(sensor.running, "The last face left")
    }

    func testLowPowerModeKeepsTheSensorsOff() async {
        var saving = true
        let (tilt, sensor, notifications) = makeTilt { saving }
        let task = Task {
            await tilt.follow()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        XCTAssertFalse(sensor.running)

        saving = false
        notifications.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertTrue(sensor.running, "They start when Low Power Mode ends")
        task.cancel()
        await task.value
    }

    func testLeaningMovesTheLightTowardTheRaisedSideAndAHeldLeanSettlesBack() async {
        let (tilt, sensor, _) = makeTilt()
        let task = await follow(tilt, sensor)
        let upright = SIMD2(0.0, 0.7)

        sensor.hold(upright, readings: 30)
        XCTAssertEqual(tilt.lean, .zero, "The way the phone is first held is level")

        // The right edge rises, so gravity pulls toward the screen's left.
        sensor.hold(SIMD2(-0.2, 0.7), readings: 20)
        XCTAssertEqual(tilt.lean.x, 0.5, accuracy: 0.1, "About 11° is half way")
        XCTAssertEqual(tilt.lean.y, 0, accuracy: 0.02)

        sensor.hold(SIMD2(-0.9, 0.2), readings: 20)
        XCTAssertGreaterThan(tilt.lean.x, 0.9)
        XCTAssertLessThanOrEqual(tilt.lean.x, 1, "A phone turned right over leans no further than all the way")
        XCTAssertLessThanOrEqual(tilt.lean.y, 1)

        sensor.hold(SIMD2(-0.2, 0.7), readings: 1500)
        XCTAssertEqual(tilt.lean.x, 0, accuracy: 0.05, "Held for a while, the new way is level")
        XCTAssertEqual(tilt.lean.y, 0, accuracy: 0.05)
        task.cancel()
        await task.value
    }

    func testAPhoneHeldStillRedrawsNothing() async {
        let (tilt, sensor, _) = makeTilt()
        let task = await follow(tilt, sensor)
        sensor.hold(SIMD2(0, 0.7))
        let changes = Count()
        withObservationTracking {
            _ = tilt.lean
        } onChange: {
            changes.value += 1
        }

        for reading in 0..<300 {
            sensor.hold(SIMD2(reading.isMultiple(of: 2) ? 0.002 : -0.002, 0.7))
        }
        XCTAssertEqual(changes.value, 0, "A hand's tremor is not a lean")

        sensor.hold(SIMD2(-0.3, 0.7), readings: 10)
        XCTAssertEqual(changes.value, 1, "A real lean is")
        task.cancel()
        await task.value
    }

    func testGravityIsReadTheWayTheInterfaceFaces() {
        // The phone stands upright in each orientation: gravity pulls toward
        // the screen's bottom.
        let upright: [(UIInterfaceOrientation, SIMD2<Double>)] = [
            (.portrait, SIMD2(0, -1)),
            (.portraitUpsideDown, SIMD2(0, 1)),
            (.landscapeLeft, SIMD2(1, 0)),
            (.landscapeRight, SIMD2(-1, 0)),
        ]
        for (orientation, device) in upright {
            XCTAssertEqual(MotionGravitySensor.screen(device, facing: orientation), SIMD2(0, 1), "\(orientation.rawValue)")
        }
        XCTAssertEqual(MotionGravitySensor.screen(SIMD2(1, 0), facing: .portrait), SIMD2(1, 0), "The device's right is the screen's right in portrait")
        XCTAssertEqual(MotionGravitySensor.screen(SIMD2(0, 1), facing: .landscapeLeft), SIMD2(1, 0), "and its top is the screen's right with the Home side on the left")
    }

    // MARK: The drawn face

    /// The face drawn at one pixel a face unit.
    private func pixels(of face: some View) throws -> (Int, Int) -> (red: Int, green: Int, blue: Int) {
        let renderer = ImageRenderer(content: face)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 100)
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 400,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let bytes = Array(UnsafeBufferPointer(start: data, count: 100 * 100 * 4))
        return { x, y in
            let at = (y * 100 + x) * 4
            return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
        }
    }

    func testAFaceCarriesTheDesktopsGlossAndShadeAndBothShiftAsThePhoneLeans() throws {
        let avatar = BotAvatar(shape: .circle, color: .teal)
        let level = try pixels(of: BotFace(avatar: avatar, size: 100).environment(\.deviceTilt, .level))
        let plain = level(20, 60)
        let gloss = level(33, 27)
        let shade = level(72, 80)

        XCTAssertGreaterThan(gloss.red, plain.red + 60, "The gloss sits near the crown")
        XCTAssertLessThan(shade.green, plain.green - 20, "The shade falls on the far side")
        XCTAssertEqual(level(60, 36).red, plain.red, accuracy: 2, "Beside the gloss is plain colour")
        XCTAssertEqual(level(34, 48).green, plain.green, accuracy: 2, "as is the near side")

        let leaning = DeviceTilt(lean: SIMD2(1, 1))
        let leant = try pixels(of: BotFace(avatar: avatar, size: 100).environment(\.deviceTilt, leaning))
        XCTAssertGreaterThan(leant(60, 36).red, plain.red + 60, "The gloss moved toward the raised side")
        XCTAssertEqual(leant(17, 27).red, plain.red, accuracy: 2, "and left where it was")
        XCTAssertLessThan(leant(34, 48).green, plain.green - 20, "The shade moved the other way, across the near side")

        let small = try pixels(of: BotFace(avatar: avatar, size: 18).frame(width: 100, height: 100).environment(\.deviceTilt, .level))
        XCTAssertEqual(small(47, 44).red, small(53, 55).red, "A face too small to read it is flat")
    }
}
