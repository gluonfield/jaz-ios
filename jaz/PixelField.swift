import SwiftUI

// The desktop welcome screen is a particle field that renders the jaz
// wordmark. On mobile we keep the same vocabulary — drifting brand-tinted
// particles, animated rainbow wordmark — but compact and Canvas-based so it
// stays smooth on any device. The field calms (slows + dims) while a connect
// form is presented, the same affordance the desktop uses.

struct PixelField: View {
    var calm: Bool = false

    @State private var seeds: [Particle] = Particle.scatter(count: 90)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: false)) { context in
            Canvas { ctx, size in
                let t = context.date.timeIntervalSinceReferenceDate
                draw(ctx: &ctx, size: size, time: t)
            }
        }
        .opacity(calm ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.45), value: calm)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let speed = calm ? 0.18 : 0.45
        for p in seeds {
            // Slow lissajous-style drift seeded per-particle so the field
            // never feels mechanical.
            let dx = sin(time * speed * p.driftX + p.phase) * p.amplitudeX
            let dy = cos(time * speed * p.driftY + p.phase * 1.3) * p.amplitudeY
            let x = p.origin.x * size.width + dx
            let y = p.origin.y * size.height + dy

            // Soft pulse on alpha so individual dots breathe.
            let pulse = 0.55 + 0.45 * sin(time * 0.6 + p.phase)
            let alpha = p.baseAlpha * pulse * (calm ? 0.6 : 1.0)

            let rect = CGRect(x: x - p.radius, y: y - p.radius,
                              width: p.radius * 2, height: p.radius * 2)
            ctx.fill(
                Path(ellipseIn: rect),
                with: .color(JazTheme.primary.opacity(alpha))
            )
        }
    }
}

private struct Particle: Identifiable {
    let id = UUID()
    var origin: CGPoint        // normalized 0..1
    var radius: CGFloat
    var driftX: Double
    var driftY: Double
    var amplitudeX: Double
    var amplitudeY: Double
    var phase: Double
    var baseAlpha: Double

    static func scatter(count: Int) -> [Particle] {
        (0..<count).map { _ in
            Particle(
                origin: CGPoint(x: .random(in: 0...1), y: .random(in: 0...1)),
                radius: CGFloat.random(in: 0.6...2.4),
                driftX: Double.random(in: 0.2...0.6),
                driftY: Double.random(in: 0.2...0.6),
                amplitudeX: Double.random(in: 8...28),
                amplitudeY: Double.random(in: 8...28),
                phase: Double.random(in: 0...(.pi * 2)),
                baseAlpha: Double.random(in: 0.08...0.32)
            )
        }
    }
}

// MARK: - Animated jaz wordmark
// Rainbow ramp behind the glyphs (background-clip: text equivalent via mask).
// Slides indefinitely; reduce-motion users get a still cobalt fill.

struct JazWordmark: View {
    var fontSize: CGFloat = 72

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0

    var body: some View {
        Text("jaz")
            .font(.system(size: fontSize, weight: .bold, design: .default))
            .kerning(-2)
            .foregroundStyle(.clear)
            .overlay {
                if reduceMotion {
                    Text("jaz")
                        .font(.system(size: fontSize, weight: .bold))
                        .kerning(-2)
                        .foregroundStyle(JazTheme.primary)
                } else {
                    GeometryReader { proxy in
                        LinearGradient(
                            stops: stops,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: proxy.size.width * 3)
                        .offset(x: -proxy.size.width * 2 * phase)
                        .mask(
                            Text("jaz")
                                .font(.system(size: fontSize, weight: .bold))
                                .kerning(-2)
                        )
                    }
                }
            }
            .frame(height: fontSize * 1.05)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
            .accessibilityLabel("jaz")
    }

    // 3-hue sliding ramp matching `.jaz-gradient` in globals.css.
    private var stops: [Gradient.Stop] {
        let r1 = JazTheme.rainbow[0]
        let r3 = JazTheme.rainbow[2]
        let r5 = JazTheme.rainbow[4]
        return [
            .init(color: r1, location: 0.00),
            .init(color: r3, location: 0.33),
            .init(color: r5, location: 0.66),
            .init(color: r1, location: 1.00),
        ]
    }
}
