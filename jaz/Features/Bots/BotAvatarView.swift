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

/// A bot's face, drawn on the desktop's 100×100 grid. A working face bobs and
/// glances around unless motion is reduced.
struct BotFace: View {
    var avatar: BotAvatar
    var size: CGFloat
    var working = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if working && !reduceMotion {
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                face(eyeShift: Self.glance(at: time))
                    .offset(y: -size * 0.06 * Self.bob(at: time))
            }
        } else {
            face(eyeShift: 0)
        }
    }

    private func face(eyeShift: CGFloat) -> some View {
        Canvas { context, canvasSize in
            context.scaleBy(x: canvasSize.width / 100, y: canvasSize.height / 100)
            let fill = avatar.color.fill
            let body = Self.body(for: avatar.shape)
            context.fill(body, with: .color(fill))
            if let width = Self.roundingStroke(for: avatar.shape) {
                context.stroke(body, with: .color(fill), style: StrokeStyle(lineWidth: width, lineJoin: .round))
            }
            let eyes = Self.eyeCenter(for: avatar.shape)
            var eyePath = Path()
            eyePath.move(to: CGPoint(x: 45 + eyeShift, y: eyes - 7))
            eyePath.addLine(to: CGPoint(x: 49 + eyeShift, y: eyes + 7))
            eyePath.move(to: CGPoint(x: 65 + eyeShift, y: eyes - 7))
            eyePath.addLine(to: CGPoint(x: 69 + eyeShift, y: eyes + 7))
            context.stroke(
                eyePath,
                with: .color(Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1F / 255)),
                style: StrokeStyle(lineWidth: 7, lineCap: .round)
            )
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: 0.25)
        .accessibilityHidden(true)
    }

    // Shapes from the desktop `BotAvatar`; relative SVG commands are resolved
    // to absolute points.
    static func body(for shape: BotShape) -> Path {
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

    /// Triangle and hex round their corners with a same-colour stroke.
    private static func roundingStroke(for shape: BotShape) -> CGFloat? {
        switch shape {
        case .triangle: 16
        case .hex: 12
        default: nil
        }
    }

    private static func eyeCenter(for shape: BotShape) -> CGFloat {
        switch shape {
        case .pill: 42
        case .triangle: 58
        case .cloud: 54
        case .drop: 60
        default: 46
        }
    }

    /// 0 → 1 → 0 over 1.2s, eased.
    private static func bob(at time: TimeInterval) -> CGFloat {
        let phase = time.truncatingRemainder(dividingBy: 1.2) / 1.2
        return CGFloat((1 - cos(phase * 2 * .pi)) / 2)
    }

    /// The desktop's glance keyframes: x 0, 5, 5, -5, -5, 0 over 2.8s.
    private static func glance(at time: TimeInterval) -> CGFloat {
        let times: [Double] = [0, 0.15, 0.4, 0.55, 0.8, 1]
        let values: [Double] = [0, 5, 5, -5, -5, 0]
        let phase = time.truncatingRemainder(dividingBy: 2.8) / 2.8
        for index in 1..<times.count where phase <= times[index] {
            let span = times[index] - times[index - 1]
            let local = span > 0 ? (phase - times[index - 1]) / span : 1
            let eased = local * local * (3 - 2 * local)
            return CGFloat(values[index - 1] + (values[index] - values[index - 1]) * eased)
        }
        return 0
    }
}

/// One face for a bot; a group overlaps its first two members. A working bot
/// wears a green dot, like someone online; otherwise an unread reply or a
/// failure marks it.
struct BotIcon: View {
    enum Badge {
        case unread
        case failed
    }

    var avatars: [BotAvatar]
    var size: CGFloat
    var working = false
    var badge: Badge?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if avatars.count < 2 {
                BotFace(avatar: avatars.first ?? .missing, size: size, working: working)
            } else {
                let member = (size * 0.72).rounded()
                BotFace(avatar: avatars[0], size: member)
                BotFace(avatar: avatars[1], size: member)
                    .offset(x: size - member, y: size - member)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if let dotColor {
                let side = max(7, (size * 0.24).rounded())
                Circle()
                    .fill(dotColor)
                    .frame(width: side, height: side)
                    .overlay(Circle().stroke(JazTheme.bg, lineWidth: 2))
                    .offset(x: 1, y: -1)
            }
        }
    }

    private var dotColor: Color? {
        if working { return JazTheme.ok }
        switch badge {
        case .unread: return JazTheme.primary
        case .failed: return JazTheme.danger
        case nil: return nil
        }
    }
}

extension BotIcon.Badge {
    init?(_ bot: Bot) {
        if bot.status == "error" {
            self = .failed
        } else if bot.unread {
            self = .unread
        } else {
            return nil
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
