import SwiftUI

/// Desktop's goal bar above the composer: the goal's status and objective
/// on one line, opening to the tokens it has used.
struct GoalStatusBar: View {
    var goal: ThreadGoal

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var objective: String? {
        goal.objective?.trimmed.nilIfEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.3)) {
                    expanded.toggle()
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    summary
                        .lineLimit(expanded ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if objective != nil {
                        LucideGlyph(icon: .chevronDown, size: 16)
                            .foregroundStyle(JazTheme.primaryStrong.opacity(0.7))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                }
                // The bar stays desktop's height; its touch area reaches a
                // phone's.
                .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(PressableButtonStyle(pressedScale: 0.99))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                GoalTokens(goal: goal)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(JazTheme.primarySoft.opacity(0.7))
                .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(JazTheme.primary.opacity(0.2), lineWidth: 1)
        )
    }

    private var summary: Text {
        let label = Text(goal.statusLabel)
            .font(JazFont.ui(13, weight: .medium))
            .foregroundStyle(JazTheme.primaryStrong)
        guard let objective else { return label }
        let detail = Text(objective)
            .font(JazFont.ui(13))
            .foregroundStyle(JazTheme.ink2)
        return label + Text("  ") + detail
    }
}

/// The goal's token use: a bar against its automatic-continuation limit, or
/// the count alone when it has none. Numbers roll as they change.
private struct GoalTokens: View {
    var goal: ThreadGoal

    var body: some View {
        if let progress = goal.tokenProgress {
            HStack(spacing: 8) {
                Capsule()
                    .fill(JazTheme.bg.opacity(0.8))
                    .frame(height: 6)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(JazTheme.primary)
                                .frame(width: proxy.size.width * progress.fraction)
                                .animation(.easeOut(duration: 0.15), value: progress.fraction)
                        }
                    }
                    .clipShape(Capsule())
                    .accessibilityElement()
                    .accessibilityLabel("\(progress.used.formatted()) goal tokens used; \(progress.budget.formatted()) automatic-continuation token limit")
                HStack(spacing: 0) {
                    rolling(progress.used)
                    Text(" used · ")
                    rolling(progress.budget)
                    Text(" auto-continue limit")
                }
                .fixedSize()
            }
            .modifier(TokenText(values: [progress.used, progress.budget]))
        } else if let used = goal.tokensUsed {
            HStack(spacing: 0) {
                rolling(used)
                Text(" goal tokens")
            }
            .modifier(TokenText(values: [used]))
        }
    }

    private func rolling(_ value: Int64) -> some View {
        Text(value.formatted())
            .contentTransition(.numericText(value: Double(value)))
    }
}

/// Desktop's token line: small, tabular and quiet, under the summary, with
/// its numbers rolling over 0.7 s.
private struct TokenText: ViewModifier {
    var values: [Int64]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .font(JazFont.ui(12))
            .monospacedDigit()
            .foregroundStyle(JazTheme.ink3)
            .padding(.top, 8)
            .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.7), value: values)
    }
}
