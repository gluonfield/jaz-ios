import SwiftUI
import UIKit

extension BotColor {
    var fill: Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// The colour drawn as text: mixed toward ink so white and the pale
    /// colours stay readable, as the desktop's `botInk`.
    var ink: Color {
        fill.mix(with: JazTheme.ink, by: 0.35)
    }
}

/// A bot's face, drawn on the desktop's 100×100 grid, showing its mood. A
/// live face moves gently (breathes, blinks, now and then looks around, and
/// acts out its mood) unless motion is reduced; any other face holds still.
/// Faces large enough to read it carry the desktop's light from the top left
/// and shade below it, and both shift as the phone tilts.
struct BotFace: View {
    var avatar: BotAvatar
    var size: CGFloat
    var mood: BotMood = .idle
    var live = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deviceTilt) private var deviceTilt
    @State private var timing = FaceMotion.Timing()

    /// The desktop lights faces from 24 points; a phone's finer screen shows
    /// the light on the 22 point faces of a chat too.
    private var lit: Bool {
        size >= 20
    }

    private var leans: Bool {
        lit && !reduceMotion
    }

    var body: some View {
        let lean = leans ? deviceTilt.lean : .zero
        Group {
            if live && !reduceMotion {
                // Its slowest moves take seconds and its quickest over half
                // a second, which 30 frames a second draw smoothly.
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    face(
                        FaceMotion.pose(timing, mood: mood, at: context.date.timeIntervalSinceReferenceDate),
                        lean: lean,
                        bleed: FaceMotion.orbitBleed
                    )
                }
            } else {
                face(.still(FaceMotion.restingEyes(mood)), lean: lean, bleed: 0)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: 0.25)
        .accessibilityHidden(true)
        .onChange(of: mood) { previous, next in
            timing.change(from: previous, to: next, at: Date.now.timeIntervalSinceReferenceDate)
        }
        .task(id: leans) {
            guard leans else { return }
            await deviceTilt.follow()
        }
    }

    /// The canvas reaches `bleed` face units past the face on each side.
    private func face(_ pose: FaceMotion.Pose, lean: SIMD2<Double>, bleed: CGFloat) -> some View {
        Canvas { context, _ in
            context.scaleBy(x: size / 100, y: size / 100)
            context.translateBy(x: bleed, y: bleed)
            let dots = pose.orbit.map { FaceMotion.orbitDots(at: $0) } ?? []
            Self.draw(dots.filter(\.isBehind), lean: lean, in: context)

            var figure = context
            let bottom = Self.bottom(for: avatar.shape)
            figure.translateBy(x: pose.x + 50, y: pose.y + bottom)
            figure.rotate(by: .degrees(pose.tilt))
            figure.scaleBy(x: pose.sx, y: pose.sy)
            figure.translateBy(x: -50, y: -bottom)
            let fill = avatar.color.fill
            let body = Self.body(for: avatar.shape)
            figure.fill(body, with: .color(fill))
            if let width = Self.roundingStroke(for: avatar.shape) {
                figure.stroke(body, with: .color(fill), style: StrokeStyle(lineWidth: width, lineJoin: .round))
            }
            if lit {
                let leant = Self.shift(lean, by: FaceMotion.leanLight)
                let light = CGSize(width: pose.light.width + leant.width, height: pose.light.height + leant.height)
                var lighting = figure
                lighting.clip(to: Self.outline(for: avatar.shape))
                lighting.fill(
                    Path(ellipseIn: FaceMotion.shade.offsetBy(
                        dx: light.width * FaceMotion.shadeFollow,
                        dy: light.height * FaceMotion.shadeFollow
                    )),
                    with: .color(.black.opacity(0.16))
                )
                lighting.fill(
                    Path(ellipseIn: FaceMotion.highlight.offsetBy(dx: light.width, dy: light.height)),
                    with: .color(.white.opacity(0.42))
                )
            }
            let look = Self.shift(lean, by: FaceMotion.leanLook)
            let eyeLine = Self.eyeLine(for: avatar.shape)
            for (index, center) in FaceMotion.eyeCenters.enumerated() {
                var eye = figure
                let placement = FaceMotion.eyePlacement(center: center, pose: pose)
                eye.translateBy(
                    x: center + placement.slide + pose.lookX + look.width,
                    y: eyeLine + pose.lookY + look.height
                )
                eye.scaleBy(x: placement.narrow, y: pose.open)
                eye.stroke(
                    FaceMotion.eyePath(pose.eyes, left: index == 0),
                    with: .color(Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1F / 255)),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                )
            }

            Self.draw(dots.filter { !$0.isBehind }, lean: lean, in: context)
        }
        .frame(width: size * (1 + bleed / 50), height: size * (1 + bleed / 50))
    }

    /// The dots circling a thinking face; a near one leans with the phone and
    /// a far one against it.
    private static func draw(_ dots: [FaceMotion.OrbitDot], lean: SIMD2<Double>, in context: GraphicsContext) {
        let reach = shift(lean, by: FaceMotion.leanOrbit)
        for dot in dots {
            let center = CGPoint(x: dot.center.x + reach.width * dot.depth, y: dot.center.y + reach.height * dot.depth)
            let box = CGRect(x: center.x - dot.radius, y: center.y - dot.radius, width: dot.radius * 2, height: dot.radius * 2)
            context.fill(Path(ellipseIn: box), with: .color(JazTheme.ink3))
        }
    }

    private static func shift(_ lean: SIMD2<Double>, by reach: CGSize) -> CGSize {
        CGSize(width: lean.x * reach.width, height: lean.y * reach.height)
    }

    /// The shape's body; built once per shape, since a live face draws every
    /// frame.
    private static func body(for shape: BotShape) -> Path {
        bodies[shape] ?? makeBody(for: shape)
    }

    private static let bodies: [BotShape: Path] = Dictionary(uniqueKeysWithValues: BotShape.allCases.map { ($0, makeBody(for: $0)) })

    // Shapes from the desktop `BotAvatar`; relative SVG commands are resolved
    // to absolute points.
    private static func makeBody(for shape: BotShape) -> Path {
        var path = Path()
        switch shape {
        case .circle:
            path.addEllipse(in: CGRect(x: 4, y: 4, width: 92, height: 92))
        case .blob:
            path.move(to: CGPoint(x: 56, y: 5))
            path.addCurve(to: CGPoint(x: 94, y: 45), control1: CGPoint(x: 78, y: 7), control2: CGPoint(x: 94, y: 23))
            path.addCurve(to: CGPoint(x: 86, y: 81), control1: CGPoint(x: 94, y: 61), control2: CGPoint(x: 88, y: 70))
            path.addCurve(to: CGPoint(x: 52, y: 95), control1: CGPoint(x: 83, y: 94), control2: CGPoint(x: 67, y: 97))
            path.addCurve(to: CGPoint(x: 6, y: 55), control1: CGPoint(x: 27, y: 92), control2: CGPoint(x: 6, y: 80))
            path.addCurve(to: CGPoint(x: 56, y: 5), control1: CGPoint(x: 6, y: 26), control2: CGPoint(x: 29, y: 3))
            path.closeSubpath()
        case .squircle:
            path.addRoundedRect(in: CGRect(x: 6, y: 6, width: 88, height: 88), cornerSize: CGSize(width: 32, height: 32))
        case .pill:
            path.addRoundedRect(in: CGRect(x: 20, y: 4, width: 60, height: 92), cornerSize: CGSize(width: 30, height: 30))
        case .triangle:
            path.move(to: CGPoint(x: 50, y: 14))
            path.addLine(to: CGPoint(x: 88, y: 80))
            path.addLine(to: CGPoint(x: 12, y: 80))
            path.closeSubpath()
        case .hex:
            path.move(to: CGPoint(x: 50, y: 11))
            path.addLine(to: CGPoint(x: 84, y: 30.5))
            path.addLine(to: CGPoint(x: 84, y: 69.5))
            path.addLine(to: CGPoint(x: 50, y: 89))
            path.addLine(to: CGPoint(x: 16, y: 69.5))
            path.addLine(to: CGPoint(x: 16, y: 30.5))
            path.closeSubpath()
        case .cloud:
            path.addEllipse(in: CGRect(x: 10, y: 38, width: 44, height: 44))
            path.addEllipse(in: CGRect(x: 28, y: 16, width: 56, height: 56))
            path.addEllipse(in: CGRect(x: 54, y: 42, width: 40, height: 40))
            path.addRoundedRect(in: CGRect(x: 12, y: 56, width: 76, height: 26), cornerSize: CGSize(width: 13, height: 13))
        case .drop:
            path.move(to: CGPoint(x: 50, y: 4))
            path.addCurve(to: CGPoint(x: 86, y: 63), control1: CGPoint(x: 50, y: 4), control2: CGPoint(x: 86, y: 42))
            path.addRelativeArc(center: CGPoint(x: 50, y: 63), radius: 36, startAngle: .zero, delta: .degrees(180))
            path.addCurve(to: CGPoint(x: 50, y: 4), control1: CGPoint(x: 14, y: 42), control2: CGPoint(x: 50, y: 4))
            path.closeSubpath()
        }
        return path
    }

    /// The shape as drawn, rounding stroke included; worked out once per
    /// shape.
    private static func outline(for shape: BotShape) -> Path {
        outlines[shape] ?? body(for: shape)
    }

    private static let outlines: [BotShape: Path] = Dictionary(uniqueKeysWithValues: BotShape.allCases.map { shape in
        let body = body(for: shape)
        guard let width = roundingStroke(for: shape) else { return (shape, body) }
        return (shape, body.union(body.strokedPath(StrokeStyle(lineWidth: width, lineJoin: .round))))
    })

    /// Triangle and hex round their corners with a same-colour stroke.
    private static func roundingStroke(for shape: BotShape) -> CGFloat? {
        switch shape {
        case .triangle: 16
        case .hex: 12
        default: nil
        }
    }

    /// The vertical centre of the eye pair.
    private static func eyeLine(for shape: BotShape) -> CGFloat {
        switch shape {
        case .pill: 42
        case .triangle: 58
        case .cloud: 54
        case .drop: 60
        default: 46
        }
    }

    /// Where the body meets the ground, which it squashes about.
    private static func bottom(for shape: BotShape) -> CGFloat {
        switch shape {
        case .circle, .pill: 96
        case .blob, .hex: 95
        case .squircle: 94
        case .triangle: 88
        case .cloud: 82
        case .drop: 99
        }
    }
}

struct BotAvatarStack: View {
    let avatars: [BotAvatar]
    let size: CGFloat
    var mood: BotMood = .idle
    var live = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if avatars.count < 2 {
                BotFace(avatar: avatars.first ?? .missing, size: size, mood: mood, live: live)
            } else {
                let member = (size * 0.72).rounded()
                BotFace(avatar: avatars[0], size: member, mood: mood, live: live)
                BotFace(avatar: avatars[1], size: member, mood: mood, live: live)
                    .offset(x: size - member, y: size - member)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
    }
}

/// One face for a bot; a group overlaps its first two members. A live icon
/// moves, as the desktop's sidebar and panel faces do; a small one beside a
/// title holds still. A dot marks what the face cannot show (a waiting
/// question, a failure, an unread reply, or work the face is not acting
/// out), and the main bot wears a star.
struct BotIcon: View {
    let bot: Bot
    var size: CGFloat
    var live = false

    @Environment(BotStore.self) private var bots
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BotAvatarStack(avatars: bots.avatars(for: bot), size: size, mood: bot.mood, live: live)
        .overlay(alignment: .topTrailing) {
            if let indicator = bot.indicator(faceMoves: live && !reduceMotion) {
                let side = max(7, (size * 0.24).rounded())
                Circle()
                    .fill(Self.color(indicator))
                    .frame(width: side, height: side)
                    .overlay(Circle().stroke(JazTheme.bg, lineWidth: 2))
                    .offset(x: 1, y: -1)
                    .accessibilityLabel(Self.label(indicator))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if bot.isMain {
                let side = (size * 0.32).rounded()
                Image(systemName: "star.fill")
                    .font(.system(size: (size * 0.17).rounded(), weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: side, height: side)
                    .background(Circle().fill(JazTheme.accent))
                    .overlay(Circle().stroke(JazTheme.bg, lineWidth: 2))
                    .offset(x: 2, y: 2)
                    .accessibilityLabel("Main bot")
            }
        }
    }

    private static func color(_ indicator: Bot.Indicator) -> Color {
        switch indicator {
        case .waiting: JazTheme.accent
        case .working: JazTheme.ok
        case .failed: JazTheme.danger
        case .unread: JazTheme.primary
        }
    }

    private static func label(_ indicator: Bot.Indicator) -> String {
        switch indicator {
        case .waiting: "Waiting for your answer"
        case .working: "Working"
        case .failed: "Failed"
        case .unread: "Unread"
        }
    }
}

/// The desktop rail's Bots glyph: a rounded face with two glancing eyes, as a
/// template image for menus.
enum BotsGlyph {
    static let image: UIImage = {
        let side: CGFloat = 24
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let image = renderer.image { _ in
            UIColor.black.setStroke()
            let face = UIBezierPath(roundedRect: CGRect(x: 3, y: 3, width: 18, height: 18), cornerRadius: 7)
            face.lineWidth = 2
            face.stroke()
            let eyes = UIBezierPath()
            eyes.move(to: CGPoint(x: 11, y: 9.3))
            eyes.addLine(to: CGPoint(x: 11.8, y: 12.3))
            eyes.move(to: CGPoint(x: 14.8, y: 9.3))
            eyes.addLine(to: CGPoint(x: 15.6, y: 12.3))
            eyes.lineWidth = 2.2
            eyes.lineCapStyle = .round
            eyes.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()
}
