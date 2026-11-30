import SwiftUI

/// The mark before a child thread's title: a short stem that bends through a
/// wide, soft corner into an arrow pointing at the title, with round caps and
/// joins. It reads as desktop's Lucide `corner-down-right` with a gentler
/// bend. The arrow's shaft runs through the vertical middle of its frame, so
/// centring the frame on a title line points the arrow at that line.
struct ChildThreadArrow: View {
    var size: CGFloat

    var body: some View {
        ChildThreadArrowShape()
            .stroke(style: StrokeStyle(
                lineWidth: size * ChildThreadArrowShape.lineWidth,
                lineCap: .round,
                lineJoin: .round
            ))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Drawn on a unit square and scaled to its rect.
private struct ChildThreadArrowShape: Shape {
    static let lineWidth: CGFloat = 0.11
    private static let stemX: CGFloat = 0.16
    private static let stemTop: CGFloat = 0.07
    private static let shaftY: CGFloat = 0.5
    private static let cornerRadius: CGFloat = 0.3
    /// Handle length as a share of the radius. A circle's quarter arc uses
    /// 0.552; a longer handle eases the curvature into the straight runs.
    private static let cornerHandle: CGFloat = 0.62
    private static let tipX: CGFloat = 0.88
    private static let headArm: CGFloat = 0.22

    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        let radius = Self.cornerRadius
        let handle = radius * Self.cornerHandle
        let bendStart = Self.shaftY - radius
        let bendEnd = Self.stemX + radius

        var path = Path()
        path.move(to: point(Self.stemX, Self.stemTop))
        path.addLine(to: point(Self.stemX, bendStart))
        path.addCurve(
            to: point(bendEnd, Self.shaftY),
            control1: point(Self.stemX, bendStart + handle),
            control2: point(bendEnd - handle, Self.shaftY)
        )
        path.addLine(to: point(Self.tipX, Self.shaftY))

        path.move(to: point(Self.tipX - Self.headArm, Self.shaftY - Self.headArm))
        path.addLine(to: point(Self.tipX, Self.shaftY))
        path.addLine(to: point(Self.tipX - Self.headArm, Self.shaftY + Self.headArm))
        return path
    }
}

extension VerticalAlignment {
    private enum ChildThreadTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    /// The middle of the title line a child thread's arrow points at, for
    /// rows whose title sits above other lines.
    static let childThreadTitle = VerticalAlignment(ChildThreadTitle.self)
}
