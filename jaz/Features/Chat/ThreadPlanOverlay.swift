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

struct ThreadPlanButton: View {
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

struct ThreadPlanOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: ThreadPlanProgress
    let isOpen: Bool
    let dismiss: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                if isOpen {
                    Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16)
                        .ignoresSafeArea(edges: .bottom)
                        .onTapGesture(perform: dismiss)
                        .accessibilityHidden(true)
                        .transition(.opacity)

                    ThreadPlanCard(progress: progress, dismiss: dismiss)
                        .frame(maxWidth: 440)
                        .frame(maxHeight: max(0, min(490, geometry.size.height - 20)), alignment: .top)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .transition(reduceMotion ? .opacity : .offset(y: -8)
                            .combined(with: .scale(scale: 0.98, anchor: .top))
                            .combined(with: .opacity))
                }
            }
        }
        .allowsHitTesting(isOpen)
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
                    .defaultScrollAnchor(.top)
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

    private var marker: (symbol: String, tint: Color, label: String) {
        switch step.state {
        case .completed: ("checkmark.circle.fill", JazTheme.ok, "Complete")
        case .active: ("circle.inset.filled", JazTheme.running, "In progress")
        case .pending: ("circle", JazTheme.ink3, "Pending")
        case nil: ("circle.fill", JazTheme.ink3, "")
        }
    }

    var body: some View {
        let active = step.state == .active
        let completed = step.state == .completed
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: marker.symbol)
                .font(.jazSystem(step.state == nil ? 5 : 15, weight: .medium))
                .foregroundStyle(marker.tint)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if active {
                    Text("In progress")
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
        .accessibilityValue(marker.label)
    }
}
