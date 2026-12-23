import SwiftUI

struct ThreadPlanProgress {
    struct Step {
        let entry: PlanEntry
        let state: PlanStepState?
    }

    let key: String
    let steps: [Step]

    init(_ plan: PlanSurface) {
        key = plan.key
        steps = plan.entries.map { Step(entry: $0, state: SessionEventLogic.planStepState($0)) }
    }

    var completed: Int { steps.filter { $0.state == .completed }.count }
    var tracksStatus: Bool { steps.contains { $0.state != nil } }

    var activeStep: Step? { steps.first { $0.state == .active } }
}

struct ThreadPlanTrigger {
    let activeText: String?
    let open: () -> Void

    func button<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button(action: open) {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows plan steps")
        .anchorPreference(key: ThreadPlanAnchor.self, value: .bounds) { $0 }
    }
}

private struct ThreadPlanAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ThreadPlanPresentation<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var openPlanKey: String?

    let plan: PlanSurface?
    @ViewBuilder var content: (ThreadPlanTrigger?) -> Content

    var body: some View {
        let progress = plan.flatMap { $0.entries.isEmpty ? nil : ThreadPlanProgress($0) }
        let isOpen = openPlanKey != nil && openPlanKey == progress?.key
        let trigger = progress.map { plan in
            ThreadPlanTrigger(activeText: plan.activeStep?.entry.content) { openPlanKey = plan.key }
        }
        content(trigger)
            .accessibilityHidden(isOpen)
            .overlayPreferenceValue(ThreadPlanAnchor.self) { anchor in
                GeometryReader { geometry in
                    ZStack(alignment: .bottomLeading) {
                        if isOpen, let anchor, let progress, geometry.size.width > 0 {
                            // The thread overlay leaves the native Back button tappable.
                            Button(action: close) {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss plan steps")
                            .keyboardShortcut(.cancelAction)
                            .ignoresSafeArea(edges: .bottom)

                            popover(steps: progress.steps, anchoredTo: geometry[anchor], in: geometry.size)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                .allowsHitTesting(isOpen)
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: isOpen)
                .onChange(of: anchor != nil) { _, hasAnchor in
                    if !hasAnchor { close() }
                }
            }
            .onChange(of: progress?.key) { _, _ in close() }
            .onDisappear(perform: close)
    }

    private func popover(steps: [ThreadPlanProgress.Step], anchoredTo trigger: CGRect, in size: CGSize) -> some View {
        let rtl = layoutDirection == .rightToLeft
        let triggerLeading = rtl ? size.width - trigger.maxX : trigger.minX
        let anchor = triggerLeading + min(30, trigger.width / 2)
        let margin = min(JazSpacing.md, size.width / 4)
        let width = min(305, size.width - 2 * margin)
        let leading = min(max(anchor - 67, margin), size.width - width - margin)
        let tipInset = min(24, width / 2)
        let pointer = min(max(anchor - leading, tipInset), width - tipInset)
        let tipX = rtl ? width - pointer : pointer
        let gap: CGFloat = 10
        let roomAbove = trigger.minY - gap - JazSpacing.md
        // Prefer the space above the line, using the other edge only when a row cannot fit.
        let above = roomAbove >= ThreadPlanPopover.minimumHeight
        let availableHeight = above ? roomAbove : size.height - trigger.maxY - gap - JazSpacing.md
        let inset = above ? size.height - trigger.minY + gap : trigger.maxY + gap

        return ThreadPlanPopover(steps: steps, tipX: tipX, pointsDown: above, availableHeight: availableHeight)
            .frame(width: width)
            .accessibilityAction(.escape, close)
            .transition(.scale(scale: 0.98, anchor: UnitPoint(x: tipX / width, y: above ? 1 : 0))
                .combined(with: .offset(y: above ? 3 : -3))
                .combined(with: .opacity))
            .padding(.leading, leading)
            .padding(above ? .bottom : .top, inset)
            .frame(maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
    }

    private func close() {
        openPlanKey = nil
    }
}
