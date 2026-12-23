import SwiftUI

struct ThreadPlanProgress {
    struct Step {
        let entry: PlanEntry
        let state: PlanStepState?
    }

    let steps: [Step]

    init(_ plan: PlanSurface) {
        steps = plan.entries.map { Step(entry: $0, state: SessionEventLogic.planStepState($0)) }
    }

    var completed: Int { steps.filter { $0.state == .completed }.count }
    var tracksStatus: Bool { steps.contains { $0.state != nil } }

    var currentStep: Step? {
        steps.first { $0.state == .active }
            ?? steps.first { $0.state != .completed }
            ?? steps.last
    }
}

struct ThreadPlanPresentation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    let plan: PlanSurface?
    @State private var openPlanKey: String?
    @State private var triggerLeading: CGFloat = 0

    func body(content: Content) -> some View {
        let progress = plan.map { ThreadPlanProgress($0) }
        let step = progress?.currentStep
        let planKey = step == nil ? nil : plan?.key
        let isOpen = openPlanKey != nil && openPlanKey == planKey
        content
            .accessibilityHidden(isOpen)
            .overlay {
                // Keep the dismissal surface inside the thread, below the native toolbar.
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        if isOpen, let progress, geometry.size.width > 0 {
                            Color.clear
                                .contentShape(Rectangle())
                                .ignoresSafeArea(edges: .bottom)
                                .onTapGesture(perform: close)
                                .accessibilityHidden(true)

                            popover(steps: progress.steps, in: geometry)
                        }
                    }
                }
                .allowsHitTesting(isOpen)
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: isOpen)
            }
            .toolbar {
                if let planKey, let step {
                    ToolbarItem(placement: .principal) {
                        Button {
                            openPlanKey = isOpen ? nil : planKey
                        } label: {
                            HStack(spacing: 7) {
                                Text(step.entry.content)
                                    .font(JazFont.ui(11, weight: isOpen ? .semibold : .medium))
                                    .foregroundStyle(JazTheme.ink2)
                                    .lineLimit(1)
                                    .liveShimmer(active: step.state == .active, color: JazTheme.ink2)
                                if isOpen {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(JazTheme.ink3)
                                        .accessibilityHidden(true)
                                }
                            }
                            .onGeometryChange(for: CGFloat.self, of: { leadingEdge(of: $0.frame(in: .global)) }) {
                                triggerLeading = $0
                            }
                            .frame(maxWidth: 200, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(isOpen ? .cancelAction : nil)
                        .accessibilityHint(isOpen ? "Hides plan steps" : "Shows plan steps")
                    }
                }
            }
            .onChange(of: planKey) { _, _ in close() }
            .onDisappear(perform: close)
    }

    private func popover(steps: [ThreadPlanProgress.Step], in geometry: GeometryProxy) -> some View {
        let bounds = geometry.frame(in: .global)
        let anchor = triggerLeading - leadingEdge(of: bounds) + 30
        let margin = min(JazSpacing.md, bounds.width / 4)
        let width = min(305, bounds.width - 2 * margin)
        let leading = min(max(anchor - 67, margin), bounds.width - width - margin)
        let tipInset = min(24, width / 2)
        let pointer = min(max(anchor - leading, tipInset), width - tipInset)
        let tipX = layoutDirection == .rightToLeft ? width - pointer : pointer

        return ThreadPlanPopover(steps: steps, tipX: tipX, availableHeight: bounds.height - 1)
            .frame(width: width)
            .accessibilityAction(.escape, close)
            .transition(.scale(scale: 0.98, anchor: UnitPoint(x: tipX / width, y: 0))
                .combined(with: .offset(y: -3))
                .combined(with: .opacity))
            .padding(.leading, leading)
            .padding(.top, 1)
    }

    // Compare the toolbar and body in global coordinates, increasing toward the trailing edge.
    private func leadingEdge(of frame: CGRect) -> CGFloat {
        layoutDirection == .rightToLeft ? -frame.maxX : frame.minX
    }

    private func close() {
        openPlanKey = nil
    }
}
