import SwiftUI

struct ThreadPlanProgress {
    struct Step {
        let entry: PlanEntry
        let state: PlanStepState?
    }

    let steps: [Step]
    let strikeCompleted: Bool
    let completed: Int
    let tracksStatus: Bool

    init(_ plan: PlanSurface) {
        steps = plan.entries.map { Step(entry: $0, state: SessionEventLogic.planStepState($0)) }
        strikeCompleted = plan.strikeCompleted
        completed = steps.filter { $0.state == .completed }.count
        tracksStatus = steps.contains { $0.state != nil }
    }

    var summary: String {
        if let active = steps.first(where: { $0.state == .active }) {
            return active.entry.content
        }
        return completed == steps.count ? "Plan complete" : "Plan"
    }

    var status: String {
        tracksStatus ? "\(completed) of \(steps.count) complete" : "\(steps.count) steps"
    }

    var fraction: Double {
        Double(completed) / Double(max(steps.count, 1))
    }
}

struct ThreadPlanPresentation: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let plan: PlanSurface?
    @State private var openPlanKey: String?

    private var isOpen: Bool { openPlanKey != nil && openPlanKey == plan?.key }

    func body(content: Content) -> some View {
        let progress = plan.map(ThreadPlanProgress.init)
        content
            .accessibilityHidden(isOpen)
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if isOpen, let progress {
                        Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16)
                            .ignoresSafeArea(edges: .bottom)
                            .onTapGesture(perform: close)
                            .accessibilityHidden(true)
                            .transition(.opacity)

                        ThreadPlanCard(progress: progress, dismiss: close)
                            .frame(maxWidth: 440, maxHeight: 490, alignment: .top)
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                            .padding(.bottom, 14)
                            .transition(reduceMotion ? .opacity : .offset(y: -8)
                                .combined(with: .scale(scale: 0.98, anchor: .top))
                                .combined(with: .opacity))
                    }
                }
                .allowsHitTesting(isOpen)
                .animation(reduceMotion ? .easeOut(duration: 0.15)
                    : .spring(response: 0.32, dampingFraction: 0.84), value: isOpen)
            }
            .toolbar {
                if let progress {
                    ToolbarItem(placement: .principal) {
                        ThreadPlanButton(progress: progress, isOpen: isOpen) {
                            openPlanKey = isOpen ? nil : plan?.key
                        }
                    }
                }
            }
            .onChange(of: plan?.key) { _, _ in close() }
    }

    private func close() {
        openPlanKey = nil
    }
}

private struct ThreadPlanButton: View {
    let progress: ThreadPlanProgress
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(progress.summary)
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                if progress.tracksStatus {
                    ProgressView(value: progress.fraction)
                        .tint(JazTheme.ink2)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                    Text("\(progress.completed)/\(progress.steps.count)")
                        .font(JazFont.mono(10, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .frame(maxWidth: 200, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(progress.summary)
        .accessibilityValue(progress.status)
        .accessibilityHint(isOpen ? "Hides plan steps" : "Shows plan steps")
    }
}

private struct ThreadPlanCard: View {
    let progress: ThreadPlanProgress
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        VStack(spacing: 12) {
            header
            ViewThatFits(in: .vertical) {
                steps
                ScrollView { steps }
            }
        }
        .padding(14)
        .background(JazTheme.surface, in: shape)
        .overlay {
            shape.strokeBorder(JazTheme.border, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 22, y: 9)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, dismiss)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Plan")
                        .font(JazFont.ui(20, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(progress.status)
                        .font(JazFont.ui(12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(JazTheme.ink2)
                }
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.jazSystem(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 30, height: 30)
                        .background(JazTheme.surface2, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close plan")
            }
            if progress.tracksStatus {
                ProgressView(value: progress.fraction)
                    .tint(JazTheme.ok)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 4)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(progress.steps.indices, id: \.self) { index in
                ThreadPlanStepRow(step: progress.steps[index], strikeCompleted: progress.strikeCompleted)
            }
        }
    }
}

private struct ThreadPlanStepRow: View {
    let step: ThreadPlanProgress.Step
    let strikeCompleted: Bool

    private var statusLabel: String {
        switch step.state {
        case .completed: "Complete"
        case .active: "In progress"
        case .pending: "Pending"
        case nil: ""
        }
    }

    var body: some View {
        let active = step.state == .active
        let completed = step.state == .completed
        HStack(alignment: .top, spacing: 10) {
            PlanIcon(state: step.state)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if active {
                    Text(statusLabel)
                        .font(JazFont.ui(11, weight: .semibold))
                        .foregroundStyle(JazTheme.running)
                        .accessibilityHidden(true)
                }
                Text(step.entry.content)
                    .font(JazFont.ui(14, weight: active ? .semibold : .regular))
                    .foregroundStyle(completed ? JazTheme.ink2 : JazTheme.ink)
                    .strikethrough(completed && strikeCompleted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(active ? JazTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityValue(statusLabel)
    }
}
