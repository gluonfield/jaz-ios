import SwiftUI

struct LiveVoiceOrb: View {
    var level: Double
    var active: Bool
    var working: Bool
    var reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !active)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let motion = active ? 0.07 + min(max(level, 0), 1) * 0.12 : 0
            let drift = Float(sin(time * 0.6) * motion)
            let swell = Float(cos(time * 0.43) * motion)

            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5 + drift, 0.48 + swell], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1]
                ],
                colors: [
                    Color(white: 0.33), Color(white: 0.22), Color(white: 0.15),
                    Color(white: 0.81), Color(white: working ? 0.56 : 0.94), Color(white: 0.48),
                    Color(white: 0.95), Color(white: 0.85), Color(white: 0.72)
                ]
            )
            .overlay {
                LinearGradient(
                    colors: [.clear, .white.opacity(0.28), .clear],
                    startPoint: UnitPoint(x: 0.15 + Double(drift), y: 0.35),
                    endPoint: UnitPoint(x: 0.8, y: 0.85 + Double(swell))
                )
                .blendMode(.screen)
            }
            .overlay {
                Canvas { context, size in
                    let width = size.width
                    let height = size.height
                    let shift = CGFloat(drift)
                    var cloud = Path()
                    cloud.move(to: CGPoint(x: -width * 0.1, y: height * 0.7))
                    cloud.addCurve(
                        to: CGPoint(x: width * 1.1, y: height * (0.38 + shift)),
                        control1: CGPoint(x: width * 0.2, y: height * (0.28 + shift)),
                        control2: CGPoint(x: width * 0.56, y: height * (0.85 - shift))
                    )
                    cloud.addLine(to: CGPoint(x: width * 1.1, y: height * 1.1))
                    cloud.addLine(to: CGPoint(x: -width * 0.1, y: height * 1.1))
                    cloud.closeSubpath()
                    context.fill(cloud, with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.5), .white.opacity(0.02)]),
                        startPoint: CGPoint(x: width * 0.3, y: height * 0.45),
                        endPoint: CGPoint(x: width * 0.5, y: height)
                    ))
                }
                .blur(radius: 6)
                .accessibilityHidden(true)
            }
            .overlay {
                Canvas { context, size in
                    let step: CGFloat = 3
                    for row in 0..<Int(size.height / step) {
                        for column in 0..<Int(size.width / step) {
                            let hash = (row &* 73 &+ column &* 151) % 31
                            guard hash < 7 else { continue }
                            let rect = CGRect(
                                x: CGFloat(column) * step,
                                y: CGFloat(row) * step,
                                width: 0.7,
                                height: 0.7
                            )
                            context.fill(Path(rect), with: .color(.black.opacity(Double(hash) * 0.007)))
                        }
                    }
                }
                .accessibilityHidden(true)
            }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        }
    }
}
