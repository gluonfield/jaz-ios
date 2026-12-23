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
    @State private var triggerFrame: CGRect = .zero

    func body(content: Content) -> some View {
        let progress = plan.map { ThreadPlanProgress($0) }
        let presentedPlan = openPlanKey == plan?.key && progress?.currentStep != nil ? progress : nil
        let isOpen = presentedPlan != nil
        content
            .accessibilityHidden(isOpen)
            .overlay(alignment: .top) {
                // Keep the dismissal surface inside the thread, below the native toolbar.
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        if let presentedPlan {
                            Color.clear
                                .contentShape(Rectangle())
                                .ignoresSafeArea(edges: .bottom)
                                .onTapGesture(perform: close)
                                .accessibilityHidden(true)

                            popover(steps: presentedPlan.steps, in: geometry)
                        }
                    }
                }
                .allowsHitTesting(isOpen)
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: isOpen)
            }
            .toolbar {
                if let plan, let step = progress?.currentStep {
                    ToolbarItem(placement: .principal) {
                        Button {
                            openPlanKey = isOpen ? nil : plan.key
                        } label: {
                            HStack(spacing: 7) {
                                Text(step.entry.content)
                                    .font(JazFont.ui(11, weight: isOpen ? .semibold : .medium))
                                    .foregroundStyle(JazTheme.ink2)
                                    .lineLimit(1)
                                    .liveShimmer(active: step.state == .active, color: JazTheme.ink2)
                                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                                        triggerFrame = $0
                                    }
                                if isOpen {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(JazTheme.ink3)
                                        .accessibilityHidden(true)
                                }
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
            .onChange(of: plan?.key) { _, _ in close() }
            .onDisappear(perform: close)
    }

    private func popover(steps: [ThreadPlanProgress.Step], in geometry: GeometryProxy) -> some View {
        let bounds = geometry.frame(in: .global)
        let rtl = layoutDirection == .rightToLeft
        let triggerLeading = rtl ? bounds.maxX - triggerFrame.maxX : triggerFrame.minX - bounds.minX
        let anchor = triggerLeading + 30
        let margin: CGFloat = 12
        let width = min(305, max(1, bounds.width - 2 * margin))
        let leading = min(max(anchor - 67, margin), bounds.width - width - margin)
        let pointer = min(max(anchor - leading, 24), width - 24)
        let tipX = rtl ? width - pointer : pointer

        return ThreadPlanPopover(steps: steps, tipX: tipX, availableHeight: bounds.height - 1)
            .frame(width: width)
            .accessibilityAction(.escape, close)
            .transition(.scale(scale: 0.98, anchor: UnitPoint(x: tipX / width, y: 0))
                .combined(with: .offset(y: -3))
                .combined(with: .opacity))
            .padding(.leading, leading)
            .padding(.top, 1)
    }

    private func close() {
        openPlanKey = nil
    }
}
