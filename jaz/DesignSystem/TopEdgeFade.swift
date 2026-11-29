import SwiftUI

extension View {
    /// Fades a scrolling list into the background as it passes up under the
    /// title, as a transcript does, so the title, the clock and the status
    /// icons stay clear of it. It takes the place of the system scroll edge
    /// effect, which blurs the rows and washes them out.
    func jazTopEdgeFade() -> some View {
        scrollEdgeEffectHidden(true, for: .top)
            .overlay {
                TopEdgeFade()
            }
    }
}

/// The background drawn over the top safe area, easing out to nothing where
/// the list's own area begins: a fade, never a blur.
private struct TopEdgeFade: View {
    /// How far above the list's own area a row is gone: the height of the
    /// title, so the status bar above it stays clean.
    private static let reach: CGFloat = 52

    var body: some View {
        GeometryReader { list in
            let height = list.safeAreaInsets.top
            LinearGradient(stops: Self.stops(over: height), startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .offset(y: -height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Solid down to the fade, which dims a row quickly as it passes under
    /// the title and settles gently into the background.
    private static func stops(over height: CGFloat) -> [Gradient.Stop] {
        // A safe area shorter than the fade is all fade.
        let start = height > reach ? 1 - reach / height : 0
        let fade = stride(from: 0.0, through: 1.0, by: 0.125).map { fraction in
            Gradient.Stop(color: JazTheme.bg.opacity(1 - fraction * fraction), location: start + fraction * (1 - start))
        }
        return [Gradient.Stop(color: JazTheme.bg, location: 0)] + fade
    }
}
