import AppIntents
import SwiftUI
import WidgetKit

struct ArtifactWidgetView: View {
    let snapshot: ArtifactSnapshot
    let sourceID: String
    let family: WidgetFamily
    var offline = false

    @Environment(\.colorScheme) private var scheme
    private var metric: ArtifactSnapshot.Metric { snapshot.widget }
    private var accent: Color {
        scheme == .dark ? Color(red: 1, green: 0.7, blue: 0.43) : Color(red: 0.68, green: 0.3, blue: 0.09)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(snapshot.title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(metric.value, format: .number)
                            .font(.largeTitle.bold())
                            .invalidatableContent()
                        Text("/ \(metric.goal) \(metric.unit)")
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.65))
                    }
                    .accessibilityElement(children: .combine)
                    GeometryReader { rail in
                        Capsule().fill(.primary.opacity(0.12))
                        Capsule().fill(accent)
                            .frame(width: rail.size.width * min(1, CGFloat(metric.value) / CGFloat(metric.goal)))
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
                    .invalidatableContent()
                    if family != .systemLarge {
                        Spacer(minLength: 0)
                        control
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if family == .systemMedium, let samples = metric.history {
                    chart(samples)
                } else if family == .systemLarge {
                    control.fixedSize()
                }
            }
            .frame(maxHeight: family == .systemLarge ? 80 : .infinity)
            if family == .systemLarge {
                if let samples = metric.history {
                    chart(samples)
                }
                if let rows = metric.rows {
                    ForEach(rows.indices, id: \.self) { i in
                        Divider()
                        HStack {
                            Text(rows[i].label).foregroundStyle(.primary.opacity(0.65))
                            Spacer(minLength: 8)
                            Text(rows[i].value).fontWeight(.medium)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .monospacedDigit()
        .privacySensitive()
    }

    @ViewBuilder private var control: some View {
        if offline {
            Label("Offline", systemImage: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let step = metric.step {
            Button(intent: IncrementArtifact(sourceID: sourceID, snapshot: snapshot)) {
                Text("+\(step) \(metric.unit)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(.primary, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(step) \(metric.unit)")
        } else if metric.tool != nil {
            Label("Open in Jaz", systemImage: "arrow.up.right")
                .font(.caption)
        }
    }

    private func chart(_ samples: [Int]) -> some View {
        let peak = max(metric.goal, samples.max() ?? 0)
        return VStack(alignment: .leading, spacing: 7) {
            Text("Last 7 days")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary.opacity(0.65))
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(samples.indices, id: \.self) { i in
                    let value = samples[i]
                    VStack(spacing: 4) {
                        Text(value, format: .number).font(.caption2)
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(value >= metric.goal ? accent : .primary.opacity(0.32))
                                .frame(height: geo.size.height * CGFloat(value) / CGFloat(peak))
                                .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(samples.map { "\($0) \(metric.unit)" }.joined(separator: ", "))
        }
        .frame(maxWidth: .infinity)
    }
}
