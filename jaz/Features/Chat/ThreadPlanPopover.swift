import SwiftUI

struct ThreadPlanPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var rowsHeight: CGFloat?
    let steps: [ThreadPlanProgress.Step]
    let tipX: CGFloat
    let availableHeight: CGFloat

    private let rowHeight: CGFloat = 27
    private let verticalPadding: CGFloat = 6

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        let outline = ThreadPlanOutline(tipX: tipX)
        let heightLimit = max(0, min(availableHeight - 2 * verticalPadding, 320))
        ScrollView { rows }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, height in
            rowsHeight = height
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(rowsHeight ?? CGFloat(steps.count) * rowHeight, heightLimit))
        .padding(.vertical, verticalPadding)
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
                outline.strokeBorderGradient(dark: dark)
            }
            .shadow(color: .black.opacity(dark ? 0.40 : 0.17), radius: 9, y: 6)
            .shadow(color: .black.opacity(dark ? 0.22 : 0.10), radius: 2, y: 1)
        }
        .contentShape(outline)
        // Keep taps on the glass from reaching the outside dismissal surface.
        .onTapGesture {}
        .accessibilityElement(children: .contain)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(steps.indices, id: \.self) { index in
                let step = steps[index]
                HStack(spacing: 8) {
                    ZStack {
                        switch step.state {
                        case .completed:
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                        case .active:
                            Circle().frame(width: 4, height: 4)
                        case .pending, nil:
                            EmptyView()
                        }
                    }
                    .frame(width: 14)
                    .accessibilityHidden(true)

                    Text(step.entry.content)
                        .font(JazFont.ui(12, weight: step.state == .active ? .semibold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                        .liveShimmer(active: step.state == .active, color: JazTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityValue(status(of: step))
                }
                .foregroundStyle(step.state == .pending ? JazTheme.ink2 : JazTheme.ink)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(minHeight: rowHeight)
            }
        }
    }

    private func status(of step: ThreadPlanProgress.Step) -> String {
        switch step.state {
        case .completed: "Done"
        case .active: "In progress"
        case .pending: "Pending"
        case nil: ""
        }
    }
}

private struct ThreadPlanOutline: Shape {
    let tipX: CGFloat

    func path(in rect: CGRect) -> Path {
        let panel = RoundedRectangle(cornerRadius: 18).path(in: rect)
        let pointer = Path { path in
            path.move(to: CGPoint(x: tipX - 6.5, y: rect.minY + 1))
            path.addLine(to: CGPoint(x: tipX - 1.2, y: rect.minY - 5))
            path.addQuadCurve(to: CGPoint(x: tipX + 1.2, y: rect.minY - 5),
                              control: CGPoint(x: tipX, y: rect.minY - 6.4))
            path.addLine(to: CGPoint(x: tipX + 6.5, y: rect.minY + 1))
            path.closeSubpath()
        }
        return panel.union(pointer)
    }

    func strokeBorderGradient(dark: Bool) -> some View {
        stroke(LinearGradient(
            colors: [.white.opacity(dark ? 0.20 : 0.95),
                     dark ? .white.opacity(0.09) : .black.opacity(0.08)],
            startPoint: .top, endPoint: .bottom
        ), lineWidth: 1)
    }
}
