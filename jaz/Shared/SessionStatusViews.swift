import SwiftUI

struct SkeletonRows: View {
    var count: Int = 6

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(JazTheme.surface2.opacity(index.isMultiple(of: 2) ? 0.75 : 0.55))
                    .frame(height: index == 0 ? 44 : 34)
                    .redacted(reason: .placeholder)
            }
        }
        .liveShimmer(color: JazTheme.surface2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

struct RuntimeBadge: View {
    var session: JazSession

    var body: some View {
        if session.isACP {
            Text(session.runtimeRef?.agent ?? "agent")
                .font(JazFont.mono(10, weight: .medium))
                .foregroundStyle(JazTheme.primaryStrong)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(JazTheme.primarySoft))
        }
    }
}

struct StatusDot: View {
    var status: String
    var error: String?
    var updatedAt: String?
    var lastActivityAt: String?

    var body: some View {
        switch status.trimmed.lowercased() {
        case "running":
            if runningVisible {
                Circle()
                    .fill(JazTheme.running)
                    .frame(width: 7, height: 7)
                    .symbolEffect(.pulse)
                    .accessibilityLabel("Running")
            }
        case "error", "failed":
            Circle()
                .fill(JazTheme.danger)
                .frame(width: 7, height: 7)
                .accessibilityLabel(error ?? "Error")
        case "interrupted":
            Image(systemName: "pause.circle.fill")
                .font(.jazSystem(11, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
                .accessibilityLabel("Interrupted. Send a message to resume.")
        default:
            EmptyView()
        }
    }

    private var runningVisible: Bool {
        guard updatedAt != nil || lastActivityAt != nil else { return true }
        let signal = SessionLiveness.signal(
            running: true,
            updatedAt: updatedAt ?? "",
            lastActivityAt: lastActivityAt
        )
        return signal.countsAsCurrentWork
    }
}
