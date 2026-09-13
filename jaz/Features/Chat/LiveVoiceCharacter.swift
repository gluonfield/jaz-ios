import SwiftUI

/// Native Mote, using the same geometry, colors and poses as desktop's
/// VoiceVisualizer. The bundled Mote license identifies the geometry source.
struct LiveVoiceCharacter: View {
    var level: Double
    var phase: LiveVoiceSession.Phase
    var muted: Bool
    var working: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var appearedAt = Date()

    private var activity: MoteActivity {
        switch phase {
        case .connecting:
            return .connecting
        case .off, .ending:
            return .muted
        case .error:
            return .error
        case .listening:
            return muted ? .muted : working ? .working : .listening
        }
    }

    var body: some View {
        let pose = activity.pose
        let moving = !reduceMotion && scenePhase == .active && activity.moves
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { timeline in
                let time = moving ? timeline.date.timeIntervalSince(appearedAt) : 0
                let cycle = time * 2 * .pi / pose.duration
                let blinkProgress = min(1, max(0, (time.truncatingRemainder(dividingBy: 4.8) - 2.2) / 0.28))
                let blink = moving ? 1 - 0.94 * sin(.pi * blinkProgress) : 1
                let amplitude = moving ? 1 + min(1, max(0, level)) * 0.12 : 1
                ZStack {
                    MoteShape(outline: pose.body)
                        .fill(Color(red: 47 / 255, green: 141 / 255, blue: 227 / 255))
                    eye(pose.left, blink: blink)
                        .offset(x: moving ? pose.gaze * sin(cycle) : 0)
                    eye(pose.right, blink: blink)
                        .offset(x: moving ? pose.gaze * sin(cycle) : 0)
                }
                .frame(width: 320, height: 320)
                .rotationEffect(.degrees(moving ? pose.tilt * cos(cycle) : pose.tilt))
                .offset(y: moving ? cos(cycle) * 3 - 3 : 0)
                .scaleEffect(amplitude)
                .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0), value: activity)
                .animation(moving ? .easeOut(duration: 0.12) : nil, value: level)
                .scaleEffect(min(geometry.size.width, geometry.size.height) / 260)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Jaz voice character")
        .accessibilityValue(activity.rawValue)
        .allowsHitTesting(false)
    }

    private func eye(_ eye: MoteEye, blink: Double) -> some View {
        MoteShape(outline: eye.outline)
            .fill(Color(red: 244 / 255, green: 242 / 255, blue: 235 / 255))
            .scaleEffect(x: 1, y: blink, anchor: UnitPoint(x: eye.center.x / 320, y: eye.center.y / 320))
    }
}

private enum MoteActivity: String {
    case listening, working, connecting, muted, error

    var moves: Bool {
        self != .muted && self != .error
    }

    var pose: MotePose {
        switch self {
        case .listening:
            return MotePose.listening
        case .working:
            return MotePose.working
        case .connecting:
            return MotePose.connecting
        case .muted:
            return MotePose.muted
        case .error:
            return MotePose.error
        }
    }
}

private struct MotePose {
    var body: MoteOutline
    var left: MoteEye
    var right: MoteEye
    var tilt: Double
    var gaze: Double
    var duration: Double

    static let listening = MotePose(
        body: MoteBody.orb.outline,
        left: MoteEye(133, 150, 11, 29, 6), right: MoteEye(190, 157, 10, 22, 6),
        tilt: -3, gaze: 3, duration: 5.6
    )
    static let working = MotePose(
        body: MoteBody.squircle.outline,
        left: MoteEye(136, 153, 9, 23, 4), right: MoteEye(187, 153, 9, 23, 4),
        tilt: 2, gaze: 9, duration: 3.2
    )
    static let connecting = MotePose(
        body: MoteBody.egg.outline,
        left: MoteEye(128, 152, 12, 27, 12), right: MoteEye(183, 152, 12, 27, 12),
        tilt: -4, gaze: 8, duration: 3.6
    )
    static let muted = MotePose(
        body: MoteBody.pebble.outline,
        left: MoteEye(133, 159, 22, 5, -3), right: MoteEye(190, 159, 22, 5, 3),
        tilt: 0, gaze: 0, duration: 7
    )
    static let error = MotePose(
        body: MoteBody.pebble.outline,
        left: MoteEye(134, 155, 12, 25, -13), right: MoteEye(189, 155, 12, 25, -13),
        tilt: -4, gaze: 0, duration: 7
    )
}

private enum MoteBody {
    case orb, squircle, egg, pebble

    var outline: MoteOutline {
        let points = (0..<32).map { index in
            let angle = -.pi / 2 + Double(index) / 32 * 2 * .pi
            let x: Double
            let y: Double
            switch self {
            case .orb:
                let radius = 1 + 0.012 * sin(angle * 3 + 0.35)
                x = cos(angle) * 104 * radius
                y = sin(angle) * 104 * radius
            case .pebble:
                let radius = 1 + 0.035 * sin(angle * 3 + 0.4)
                x = cos(angle) * 114 * radius
                y = sin(angle) * 91 * radius
            case .egg:
                x = cos(angle) * (89 + 14 * ((sin(angle) + 1) / 2))
                y = sin(angle) * 113
            case .squircle:
                x = copysign(pow(abs(cos(angle)), 2 / 5.4), cos(angle)) * 103
                y = copysign(pow(abs(sin(angle)), 2 / 5.4), sin(angle)) * 103
            }
            return CGPoint(x: 160 + x, y: 160 + y)
        }
        // Desktop redistributes each closed ring to 32 equally spaced points.
        let lengths = points.indices.map { index in
            let next = points[(index + 1) % points.count]
            return hypot(next.x - points[index].x, next.y - points[index].y)
        }
        let perimeter = lengths.reduce(0, +)
        return MoteOutline(points: (0..<32).map { sample in
            let distance = Double(sample) / 32 * perimeter
            var covered = 0.0
            for index in points.indices {
                if covered + lengths[index] >= distance {
                    let fraction = (distance - covered) / lengths[index]
                    let point = points[index]
                    let next = points[(index + 1) % points.count]
                    return CGPoint(x: point.x + (next.x - point.x) * fraction, y: point.y + (next.y - point.y) * fraction)
                }
                covered += lengths[index]
            }
            return points[0]
        })
    }
}

private struct MoteEye {
    var center: CGPoint
    var outline: MoteOutline

    init(_ x: Double, _ y: Double, _ radiusX: Double, _ radiusY: Double, _ rotation: Double) {
        center = CGPoint(x: x, y: y)
        let rotation = rotation * .pi / 180
        outline = MoteOutline(points: (0..<16).map { index in
            let angle = -.pi / 2 + Double(index) / 16 * 2 * .pi
            let localX = radiusX * copysign(pow(abs(cos(angle)), 2 / 3), cos(angle))
            let localY = radiusY * copysign(pow(abs(sin(angle)), 2 / 3), sin(angle))
            return CGPoint(
                x: x + localX * cos(rotation) - localY * sin(rotation),
                y: y + localX * sin(rotation) + localY * cos(rotation)
            )
        })
    }
}

/// Compatible closed rings let SwiftUI morph the body and eyes in place.
private struct MoteShape: Shape {
    var outline: MoteOutline

    var animatableData: MoteOutline {
        get { outline }
        set { outline = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let points = outline.points
        guard let first = points.first else {
            return Path()
        }
        var path = Path()
        path.move(to: first)
        for index in points.indices {
            let previous = points[(index - 1 + points.count) % points.count]
            let current = points[index]
            let next = points[(index + 1) % points.count]
            let afterNext = points[(index + 2) % points.count]
            path.addCurve(
                to: next,
                control1: CGPoint(x: current.x + (next.x - previous.x) / 6, y: current.y + (next.y - previous.y) / 6),
                control2: CGPoint(x: next.x - (afterNext.x - current.x) / 6, y: next.y - (afterNext.y - current.y) / 6)
            )
        }
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 320, y: rect.height / 320))
    }
}

private struct MoteOutline: VectorArithmetic {
    var points: [CGPoint]
    static let zero = MoteOutline(points: [])

    static func + (lhs: Self, rhs: Self) -> Self {
        if lhs.points.isEmpty {
            return rhs
        }
        if rhs.points.isEmpty {
            return lhs
        }
        precondition(lhs.points.count == rhs.points.count)
        return Self(points: zip(lhs.points, rhs.points).map { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) })
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        var negative = rhs
        negative.scale(by: -1)
        return lhs + negative
    }

    mutating func scale(by rhs: Double) {
        points = points.map { CGPoint(x: $0.x * rhs, y: $0.y * rhs) }
    }

    var magnitudeSquared: Double {
        points.reduce(0) { $0 + $1.x * $1.x + $1.y * $1.y }
    }
}
