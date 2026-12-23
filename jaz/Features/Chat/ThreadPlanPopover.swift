import SwiftUI

struct ThreadPlanPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var rowsHeight: CGFloat?
    let steps: [ThreadPlanProgress.Step]
    let tipX: CGFloat
    let pointsDown: Bool
    let availableHeight: CGFloat

    private static let rowHeight: CGFloat = 27
    private static let verticalPadding: CGFloat = 6
    static var minimumHeight: CGFloat { rowHeight + 2 * verticalPadding }

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        let outline = ThreadPlanOutline(tipX: tipX, pointsDown: pointsDown)
        let heightLimit = max(0, min(availableHeight - 2 * Self.verticalPadding, 320))
        ScrollView {
            VStack(spacing: 0) {
                ForEach(steps.indices, id: \.self) { index in
                    row(steps[index])
                }
            }
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, height in rowsHeight = height }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(rowsHeight ?? CGFloat(steps.count) * Self.rowHeight, heightLimit))
        .padding(.vertical, Self.verticalPadding)
        .padding(.horizontal, 11)
        .background {
            outline.fill(LinearGradient(
                colors: dark
                    ? [Color(red: 0.188, green: 0.196, blue: 0.208).opacity(0.87),
                       Color(red: 0.114, green: 0.118, blue: 0.129).opacity(0.90)]
                    : [.white.opacity(0.84), Color(red: 0.937, green: 0.949, blue: 0.969).opacity(0.88)],
                startPoint: .topLeading, endPoint: .bottom
            ))
            .background(.regularMaterial, in: outline)
            .overlay {
                outline.stroke(LinearGradient(
                    colors: [.white.opacity(dark ? 0.20 : 0.95),
                             dark ? .white.opacity(0.09) : .black.opacity(0.08)],
                    startPoint: .top, endPoint: .bottom
                ), lineWidth: 1)
            }
            .shadow(color: .black.opacity(dark ? 0.40 : 0.17), radius: 9, y: 6)
            .shadow(color: .black.opacity(dark ? 0.22 : 0.10), radius: 2, y: 1)
        }
        .contentShape(outline)
        // Keep taps on the glass from reaching the outside dismissal surface.
        .onTapGesture {}
        .accessibilityElement(children: .contain)
    }

    private func row(_ step: ThreadPlanProgress.Step) -> some View {
        let active = step.state == .active
        let status = switch step.state {
        case .completed: "Done"
        case .active: "In progress"
        case .pending: "Pending"
        case nil: ""
        }
        return Text(step.entry.content)
            .font(JazFont.ui(12, weight: active ? .semibold : .regular))
            .fixedSize(horizontal: false, vertical: true)
            .liveShimmer(active: active, color: JazTheme.ink)
            .accessibilityValue(status)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 22)
            .overlay(alignment: .leading) {
                mark(for: step.state)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(step.state == .pending ? JazTheme.ink2 : JazTheme.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minHeight: Self.rowHeight)
    }

    @ViewBuilder
    private func mark(for state: PlanStepState?) -> some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
        case .active:
            Circle().frame(width: 4, height: 4)
        case .pending, nil:
            EmptyView()
        }
    }
}

private struct ThreadPlanOutline: Shape {
    let tipX: CGFloat
    let pointsDown: Bool

    func path(in rect: CGRect) -> Path {
        let panel = RoundedRectangle(cornerRadius: 18).path(in: rect)
        let edge = pointsDown ? rect.maxY : rect.minY
        let direction: CGFloat = pointsDown ? 1 : -1
        let pointer = Path { path in
            path.move(to: CGPoint(x: tipX - 6.5, y: edge - direction))
            path.addLine(to: CGPoint(x: tipX - 1.2, y: edge + direction * 5))
            path.addQuadCurve(to: CGPoint(x: tipX + 1.2, y: edge + direction * 5),
                              control: CGPoint(x: tipX, y: edge + direction * 6.4))
            path.addLine(to: CGPoint(x: tipX + 6.5, y: edge - direction))
            path.closeSubpath()
        }
        return panel.union(pointer)
    }
}
