import SwiftUI

/// Where an agent compacted its context: a quiet rule across the transcript,
/// labelled while it runs and once it lands. The live status line below the
/// transcript carries the running time, as it does for all other work.
struct ContextCompactionDivider: View {
    var compaction: ContextCompaction
    /// The divider is the running turn's trailing row.
    var active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .footnote) private var labelSize = 12.5
    @ScaledMetric(relativeTo: .footnote) private var symbolSize = 10.5
    @ScaledMetric(relativeTo: .footnote) private var rowHeight = 36.0

    private var label: String {
        switch compaction {
        case .running:
            active ? "Compacting context" : "Compaction stopped"
        case .completed:
            "Context compacted"
        case .failed:
            "Compaction failed"
        }
    }

    private var symbol: String {
        compaction == .failed ? "exclamationmark.circle" : "arrow.down.right.and.arrow.up.left"
    }

    var body: some View {
        HStack(spacing: 10) {
            rule
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.jazSystem(symbolSize, weight: .semibold))
                Text(label)
                    .font(JazFont.ui(labelSize, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(compaction == .failed ? JazTheme.danger : JazTheme.ink3)
            .contentTransition(.opacity)
            .fixedSize()
            rule
        }
        .frame(minHeight: rowHeight)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var rule: some View {
        Rectangle()
            .fill(JazTheme.border)
            .frame(height: 0.5)
            .frame(maxWidth: .infinity)
    }
}
