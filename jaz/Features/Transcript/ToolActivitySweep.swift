import SwiftUI

extension EnvironmentValues {
    /// Tool calls that have just arrived during a turn, which sweep in as
    /// they first show.
    @Entry var arrivedToolIDs: Set<String> = []
}

/// Which tool calls just arrived, as desktop decides it: delivered live and
/// shown for the first time. Whatever a thread shows when it opens, or brings
/// in from its stored record, renders as it is, and a call that updates in
/// place does not arrive again. A class, so recording what has shown does
/// not render the thread again.
final class ToolArrivals {
    private var sessionID: String?
    private var seen: Set<String> = []

    /// The calls among `shown` that came live and have not shown before.
    /// Nothing arrives before the thread's first commit.
    func arrived(shown: Set<String>, live: Set<String>, sessionID: String) -> Set<String> {
        guard sessionID == self.sessionID else {
            return []
        }
        return shown.intersection(live).subtracting(seen)
    }

    /// Records what the thread has shown once it is on screen.
    func commit(shown: Set<String>, sessionID: String) {
        if sessionID != self.sessionID {
            self.sessionID = sessionID
            seen = []
        }
        seen.formUnion(shown)
    }
}

/// Desktop's entrance for tool activity that arrives during a turn: a caret
/// sweeps left to right and the content appears behind it through a soft
/// edge. It plays once, when the content first shows. `shown` is a leading
/// part already on screen, such as a line's earlier phrases, which the sweep
/// starts after.
struct ToolSweepIn<Content: View>: View {
    var shown: Text?
    /// Shows the content whole, cutting short a sweep under way.
    var finished = false
    @ViewBuilder var content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var caretHeight = ActivityRowMetrics.labelSize * JazFont.scale
    @State private var time = 0.0

    var body: some View {
        content
            .modifier(ToolSweepEffect(
                time: time,
                shown: shown,
                finished: finished || reduceMotion,
                caretHeight: caretHeight
            ))
            .onAppear {
                withAnimation(.linear(duration: ToolSweepEffect.duration)) {
                    time = 1
                }
            }
    }
}

/// The sweep at one moment. `time` runs linearly from 0 to 1; the edge eases
/// along it and the caret fades on desktop's keyframes.
private struct ToolSweepEffect: ViewModifier, Animatable {
    static let duration = 0.63
    private static let feather: CGFloat = 8
    private static let caretWidth: CGFloat = 2
    private static let caretPeak = 0.98
    /// Desktop's cubic-bezier(.43, .15, .27, 1).
    private static let edgeCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.43, y: 0.15),
        endControlPoint: UnitPoint(x: 0.27, y: 1)
    )
    /// CSS `ease`, which each step of the caret's keyframes follows.
    private static let fadeCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.25, y: 0.1),
        endControlPoint: UnitPoint(x: 0.25, y: 1)
    )

    var time: Double
    var shown: Text?
    var finished: Bool
    var caretHeight: CGFloat

    var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    func body(content: Content) -> some View {
        content
            .mask(alignment: .leading) {
                HStack(spacing: 0) {
                    if let shown {
                        shown.fixedSize().hidden().background(.black)
                    }
                    GeometryReader { proxy in
                        mask(width: proxy.size.width)
                    }
                }
            }
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    if let shown {
                        shown.fixedSize().hidden()
                    }
                    GeometryReader { proxy in
                        caret(in: proxy.size)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    /// Where the edge is across a sweep `width` wide: from its start to a
    /// feather past the end. As on desktop, a sweep with no room left past
    /// earlier phrases does not play.
    private func edge(width: CGFloat) -> CGFloat {
        let whole = finished || (shown != nil && width <= Self.feather)
        return (width + Self.feather) * (whole ? 1 : Self.edgeCurve.value(at: time))
    }

    /// Opaque up to a feather behind the edge, clear past it. Past earlier
    /// phrases the fade starts no further back than where they end.
    private func mask(width: CGFloat) -> some View {
        let edge = edge(width: width)
        let fadeStart = shown == nil ? edge - Self.feather : max(0, edge - Self.feather)
        return ZStack(alignment: .leading) {
            Rectangle()
                .frame(width: max(0, fadeStart))
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: edge - fadeStart)
                .offset(x: fadeStart)
        }
    }

    /// A thin bar riding the edge, kept inside the content, fading in over
    /// the first 12% of the sweep and out over the last 17%.
    @ViewBuilder
    private func caret(in size: CGSize) -> some View {
        if !finished, size.width > Self.feather {
            RoundedRectangle(cornerRadius: 1)
                .fill(JazTheme.ink)
                .frame(width: Self.caretWidth, height: caretHeight)
                .opacity(caretOpacity)
                .offset(
                    x: min(size.width - Self.caretWidth, edge(width: size.width)),
                    y: (size.height - caretHeight) / 2
                )
        }
    }

    private var caretOpacity: Double {
        if time < 0.12 {
            return Self.caretPeak * Self.fadeCurve.value(at: time / 0.12)
        }
        if time > 0.83 {
            return Self.caretPeak * (1 - Self.fadeCurve.value(at: (time - 0.83) / 0.17))
        }
        return Self.caretPeak
    }
}
