import SwiftUI

/// How a live bot face moves, as the desktop's `faceMotion.ts`: every face
/// breathes, blinks and now and then turns to look aside; its mood adds a
/// loop of its own, and a change of mood plays one move first.
enum FaceMotion {
    enum Eyes {
        case open
        case happy
        case worried
        case sleepy
    }

    /// A pose in face units. `yaw` turns the head (-1 to 1): the eyes slide
    /// across a sphere and narrow toward its edge, and the light moves
    /// against it. `tilt` leans the head in degrees about its base, and
    /// `dots` circle a thinking face.
    struct Pose {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var tilt: CGFloat = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var lookX: CGFloat = 0
        var lookY: CGFloat = 0
        var open: CGFloat = 1
        var yaw: CGFloat = 0
        var light: CGSize = .zero
        var dots: [OrbitDot] = []
        var eyes: Eyes

        static func still(_ eyes: Eyes) -> Pose {
            Pose(eyes: eyes)
        }

        /// The pose as seen with the phone leant (-1 to 1 on each axis). The
        /// light, the eyes and the dots each move by their own amount, a
        /// near dot with the lean and a far one against it, which reads as
        /// depth.
        func leant(_ lean: SIMD2<Double>) -> Pose {
            var pose = self
            pose.light.width += lean.x * FaceMotion.leanLight.width
            pose.light.height += lean.y * FaceMotion.leanLight.height
            pose.lookX += lean.x * FaceMotion.leanLook.width
            pose.lookY += lean.y * FaceMotion.leanLook.height
            for index in pose.dots.indices {
                let depth = pose.dots[index].depth
                pose.dots[index].center.x += lean.x * FaceMotion.leanOrbit.width * depth
                pose.dots[index].center.y += lean.y * FaceMotion.leanOrbit.height * depth
            }
            return pose
        }
    }

    /// A move a change of mood plays once before the new mood's loop.
    enum Clip {
        case nod
        case cheer
        case shake

        var length: Double {
            switch self {
            case .nod: 0.6
            case .cheer: 1.4
            case .shake: 0.7
            }
        }
    }

    /// One face's own timing: a seed so faces side by side move apart, when
    /// its mood began, and the move a mood change is playing.
    struct Timing {
        var seed = Double.random(in: 0..<1)
        var moodSince = Date.now.timeIntervalSinceReferenceDate
        var clip: (clip: Clip, start: Double)?

        mutating func change(from previous: BotMood, to next: BotMood, at time: Double) {
            clip = FaceMotion.clip(from: previous, to: next).map { ($0, time) }
            moodSince = time
        }
    }

    /// The eyes' centres; drawn right of centre, so the face glances aside.
    static let eyeCenters: [CGFloat] = [47, 67]

    static func restingEyes(_ mood: BotMood) -> Eyes {
        mood == .away ? .sleepy : .open
    }

    /// A failed bot shakes once and then rests; its dot says the rest.
    static func clip(from previous: BotMood, to next: BotMood) -> Clip? {
        if next == .failed {
            return .shake
        }
        if next.isBusy && !previous.isBusy {
            return .nod
        }
        if previous.isBusy && next == .idle {
            return .cheer
        }
        return nil
    }

    static func pose(_ timing: Timing, mood: BotMood, at time: Double) -> Pose {
        if let clip = timing.clip, time - clip.start < clip.clip.length {
            return clipPose(timing, mood: mood, clip: clip.clip, at: time - clip.start, time: time)
        }
        return moodPose(timing, mood: mood, time: time)
    }

    /// An eye's stroke about its own centre; worried eyes slant apart.
    static func eyePath(_ eyes: Eyes, left: Bool) -> Path {
        switch eyes {
        case .open: openEye
        case .happy: happyEye
        case .worried: left ? worriedLeftEye : worriedRightEye
        case .sleepy: sleepyEye
        }
    }

    private static let openEye = stroke(from: CGPoint(x: -2, y: -7), to: CGPoint(x: 2, y: 7))
    private static let worriedLeftEye = stroke(from: CGPoint(x: 4, y: -3), to: CGPoint(x: -4, y: 3))
    private static let worriedRightEye = stroke(from: CGPoint(x: -4, y: -3), to: CGPoint(x: 4, y: 3))
    private static let sleepyEye = stroke(from: CGPoint(x: -5, y: 3), to: CGPoint(x: 5, y: 3))
    private static let happyEye: Path = {
        var path = Path()
        path.move(to: CGPoint(x: -6, y: 3))
        path.addQuadCurve(to: CGPoint(x: 6, y: 3), control: CGPoint(x: 0, y: -7))
        return path
    }()

    private static func stroke(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    /// How far a turned head slides an eye and how much it narrows it.
    static func eyePlacement(center: CGFloat, pose: Pose) -> (slide: CGFloat, narrow: CGFloat) {
        let angle = asin((center - 50) / 40)
        let turned = angle + pose.yaw * 0.6
        let slide = 40 * (sin(turned) - sin(angle))
        let narrow = max(0.3, cos(turned) / cos(angle))
        return (slide, narrow)
    }

    // MARK: - Light and orbit

    /// The gloss near the crown and the shade under the far side, as the
    /// desktop's ellipses; both are cut to the body. The shade moves against
    /// the light, by less.
    static let highlight = CGRect(x: 14, y: 15, width: 38, height: 24)
    static let shade = CGRect(x: 24, y: 38, width: 96, height: 84)
    static let shadeFollow: CGFloat = -0.7

    /// How far a phone leant all the way moves the light, the eyes, and the
    /// orbiting dots nearest and farthest from the eye.
    static let leanLight = CGSize(width: 10, height: 8)
    static let leanLook = CGSize(width: 3, height: 2.4)
    static let leanOrbit = CGSize(width: 5, height: 4)

    /// A dot circling a thinking face. One past the far side of its orbit is
    /// drawn behind the body, and `depth` runs from -1 there to 1 nearest
    /// the eye.
    struct OrbitDot {
        var center: CGPoint
        var radius: CGFloat
        var depth: CGFloat

        var isBehind: Bool {
            depth < 0
        }
    }

    /// How far the canvas of a circled face reaches past the face on each
    /// side, in face units, so its orbit is not cut off.
    static let orbitBleed: CGFloat = 20

    /// The desktop's two dots on a flat ellipse about the face, the second
    /// trailing the first; a near dot draws a little larger than a far one.
    static func orbitDots(at angle: Double) -> [OrbitDot] {
        zip([0, 2.6], [4.5, 3]).map { phase, radius in
            let depth = sin(angle + phase)
            return OrbitDot(
                center: CGPoint(x: 50 + 62 * cos(angle + phase), y: 52 + 18 * depth),
                radius: radius * (1 + 0.15 * depth),
                depth: depth
            )
        }
    }

    // MARK: - Poses

    // A working face's eyes move between what it works on: a look one way,
    // then the other.
    private static let glance: [(Double, Double)] = [(0, 0), (1.2, 0), (1.4, 3), (2.4, 3), (2.6, -2), (3.4, -2), (3.6, 0), (4.4, 0)]

    // Now and then the face turns a little one way, holds, the other way,
    // holds and comes back; most of the time it faces ahead.
    private static let wander: [(Double, Double)] = [(0, 0), (5, 0), (6.2, 0.5), (8.5, 0.5), (9.7, -0.45), (12, -0.45), (13.2, 0), (16, 0)]

    private static func moodPose(_ timing: Timing, mood: BotMood, time: Double) -> Pose {
        let local = time - timing.moodSince
        var pose = Pose.still(restingEyes(mood))
        let breath = sin((time + timing.seed * 5) * .pi / 2)
        pose.sy = 1 + 0.025 * breath
        pose.sx = 1 - 0.015 * breath
        pose.open = 1 - 0.9 * blink(time, seed: timing.seed)
        pose.yaw = track(wander, time + timing.seed * 11)
        pose.lookY = sin(time * 0.4 + timing.seed * 5) * 0.8
        switch mood {
        case .thinking:
            pose.lookX = 4
            pose.lookY = -5
            pose.tilt = sin(local * 1.3) * 5
            pose.yaw = 0
            pose.dots = orbitDots(at: local * 2.4)
        case .working:
            pose.y = -2.5 * abs(sin(local * .pi / 1.6))
            pose.lookX = track(glance, local)
            pose.yaw *= 0.3
            pose.open *= 0.85
        case .waiting:
            let lean = 0.03 * bump(local.truncatingRemainder(dividingBy: 2.4), 0, 0.8)
            pose.sx = 1 + lean
            pose.sy = 1 + lean
            pose.yaw = 0
            pose.lookX = -7
            pose.lookY = 0
            pose.open *= 1.12
        case .away:
            pose.y = sin(time * 0.9) * 1.2
            pose.sy = 1 + 0.015 * sin(time * 0.9)
            pose.open = 1
            pose.yaw *= 0.2
        case .idle, .failed:
            break
        }
        pose.light.width = -pose.yaw * 11
        return pose
    }

    private static func clipPose(_ timing: Timing, mood: BotMood, clip: Clip, at: Double, time: Double) -> Pose {
        var pose = moodPose(timing, mood: mood, time: time)
        switch clip {
        case .nod:
            pose.sy *= 1 - 0.07 * bump(at, 0, 0.14)
            pose.y += 3 * bump(at, 0.1, 0.45)
            pose.lookY += 4 * bump(at, 0.1, 0.45)
            pose.open = 1 + 0.25 * bump(at, 0.35, 0.6)
        case .cheer:
            let squash = bump(at, 0, 0.3)
            pose.eyes = .happy
            pose.open = 1
            pose.sy = 1 - 0.05 * squash
            pose.sx = 1 + 0.035 * squash
        case .shake:
            pose.eyes = .worried
            pose.x = sin(at * 42) * 3.5 * (1 - at / Clip.shake.length)
        }
        return pose
    }

    /// How closed the eyes are: a blink every few seconds, every third a double.
    private static func blink(_ time: Double, seed: Double) -> Double {
        let period = 3.4 + seed * 1.6
        let shifted = time + seed * 7
        let local = shifted.truncatingRemainder(dividingBy: period)
        let cycle = Int((shifted / period).rounded(.down))
        let first = bump(local, 0, 0.18)
        return cycle % 3 == 2 ? max(first, bump(local, 0.26, 0.44)) : first
    }

    /// 0 outside [from, to], rising to 1 in its middle.
    private static func bump(_ value: Double, _ from: Double, _ to: Double) -> Double {
        guard value >= from, value <= to else { return 0 }
        return sin(.pi * (value - from) / (to - from))
    }

    private static func smooth(_ edge0: Double, _ edge1: Double, _ value: Double) -> Double {
        let k = min(1, max(0, (value - edge0) / (edge1 - edge0)))
        return k * k * (3 - 2 * k)
    }

    /// A looping keyframe track of (time, value) pairs, eased between keys.
    private static func track(_ keys: [(Double, Double)], _ time: Double) -> Double {
        guard let period = keys.last?.0, period > 0 else { return 0 }
        let at = time.truncatingRemainder(dividingBy: period)
        for index in 1..<keys.count where at <= keys[index].0 {
            let (t0, v0) = keys[index - 1]
            let (t1, v1) = keys[index]
            return v0 + (v1 - v0) * smooth(t0, t1, at)
        }
        return keys[0].1
    }
}
