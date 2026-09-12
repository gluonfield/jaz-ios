import SwiftUI

extension View {
    /// Desktop's live-shimmer: a single light band across the complete label.
    /// Apply before a control's padding/background so only its content shimmers.
    func liveShimmer(active: Bool = true, color: Color? = nil) -> some View {
        modifier(LiveShimmerModifier(active: active, color: color))
    }
}

private struct LiveShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment

    let active: Bool
    let color: Color?

    private var highlight: Color {
        guard let color else {
            return colorScheme == .dark
                ? JazTheme.ink.mix(with: .white, by: 0.35)
                : JazTheme.ink3.mix(with: JazTheme.bg, by: 0.7)
        }
        // Filled buttons can have light text in either theme. Choose the band
        // from the actual foreground so a white send arrow still shows activity.
        let resolved = color.resolve(in: environment)
        let luminance = resolved.red * 0.2126 + resolved.green * 0.7152 + resolved.blue * 0.0722
        return color.mix(with: luminance > 0.5 ? .black : .white, by: 0.55)
    }

    func body(content: Content) -> some View {
        content.overlay {
            if active {
                (color ?? JazTheme.ink3)
                    .overlay {
                        if !reduceMotion && scenePhase == .active {
                            ShimmerSweep(highlight: highlight)
                        }
                    }
                    .blendMode(.sourceAtop)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .compositingGroup()
    }
}

private struct ShimmerSweep: View {
    let highlight: Color

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                // CSS background-size: 300%, background-position: 0 -> -300%
                // over eight seconds moves two repeated tiles left to right.
                let phase = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 8) / 8
                let tileWidth = max(1, size.width * 3)
                let shift = phase * tileWidth * 2
                let slope = tileWidth * tan(10 * .pi / 180) / 2
                for tile in -2...0 {
                    let start = CGFloat(tile) * tileWidth + shift
                    context.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .linearGradient(
                            Gradient(stops: [
                                .init(color: .clear, location: 0.45),
                                .init(color: highlight, location: 0.5),
                                .init(color: .clear, location: 0.55)
                            ]),
                            startPoint: CGPoint(x: start, y: size.height / 2 - slope),
                            endPoint: CGPoint(x: start + tileWidth, y: size.height / 2 + slope)
                        )
                    )
                }
            }
        }
    }
}
