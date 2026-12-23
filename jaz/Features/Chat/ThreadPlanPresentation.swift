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
    let plan: PlanSurface?
    @State private var openPlanKey: String?

    func body(content: Content) -> some View {
        let progress = plan.map { ThreadPlanProgress($0) }
        let presentedPlan = openPlanKey == plan?.key ? progress : nil
        let isOpen = presentedPlan != nil
        content
            .accessibilityHidden(isOpen)
            .overlay(alignment: .top) {
                // Keep the dismissal surface inside the thread, below the native toolbar.
                ZStack(alignment: .top) {
                    if let presentedPlan {
                        Color.clear
                            .contentShape(Rectangle())
                            .ignoresSafeArea(edges: .bottom)
                            .onTapGesture(perform: close)
                            .accessibilityHidden(true)

                        ThreadPlanPopover(steps: presentedPlan.steps)
                            .padding(.horizontal, 12)
                            .padding(.top, 4)
                            .accessibilityAction(.escape, close)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(isOpen)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isOpen)
            }
            .toolbar {
                if let plan, let step = progress?.currentStep {
                    ToolbarItem(placement: .principal) {
                        Button {
                            openPlanKey = isOpen ? nil : plan.key
                        } label: {
                            Text(step.entry.content)
                                .font(JazFont.ui(11, weight: .medium))
                                .foregroundStyle(JazTheme.ink2)
                                .lineLimit(1)
                                .liveShimmer(active: step.state == .active, color: JazTheme.ink2)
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

    private func close() {
        openPlanKey = nil
    }
}

private struct ThreadPlanPopover: View {
    let steps: [ThreadPlanProgress.Step]
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        ScrollView { rows }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            min(geometry.contentSize.height, 320)
        } action: { _, height in
            viewportHeight = height
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: viewportHeight)
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
        .frame(maxWidth: 290)
        .glassEffect(.regular, in: shape)
        .contentShape(shape)
        // Keep taps on the glass from reaching the outside dismissal surface.
        .onTapGesture {}
        .accessibilityElement(children: .contain)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps.indices, id: \.self) { index in
                if index > steps.startIndex {
                    Divider()
                }
                row(steps[index])
            }
        }
    }

    private func row(_ step: ThreadPlanProgress.Step) -> some View {
        let active = step.state == .active
        let color = active ? JazTheme.ink : JazTheme.ink2
        let status = switch step.state {
        case .completed: "Done"
        case .active: "In progress"
        case .pending: "Pending"
        case nil: ""
        }
        return Text(step.entry.content)
            .font(JazFont.ui(12, weight: active ? .medium : .regular))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .liveShimmer(active: active, color: color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18)
            .overlay(alignment: .leading) {
                if step.state == .completed {
                    Image(systemName: "checkmark")
                        .font(.jazSystem(10, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 6)
            .accessibilityValue(status)
    }
}
