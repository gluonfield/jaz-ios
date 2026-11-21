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

struct ACPStateModeBadge: View {
    var state: String?
    var modes: ACPModeState?

    private var normalizedState: String {
        SessionEventLogic.normalized(state)
    }

    private var currentModeID: String {
        modes?.currentModeID?.trimmed ?? ""
    }

    private var visible: Bool {
        !normalizedState.isEmpty || !currentModeID.isEmpty
    }

    private var stateLabel: String? {
        guard !normalizedState.isEmpty else { return nil }
        switch normalizedState {
        case "starting": return "starting"
        case "running": return "running"
        case "idle": return "idle"
        case "cancelled": return "cancelled"
        case "failed", "error": return "failed"
        default: return normalizedState.replacingOccurrences(of: "_", with: " ")
        }
    }

    private var modeLabel: String? {
        guard !currentModeID.isEmpty else { return nil }
        if let mode = modes?.availableModes?.first(where: { $0.id == currentModeID }),
           let name = mode.name?.trimmed,
           !name.isEmpty {
            return name
        }
        if currentModeID == modes?.planModeID?.trimmed {
            return "plan"
        }
        if currentModeID == modes?.executionModeID?.trimmed {
            return "execute"
        }
        return currentModeID.replacingOccurrences(of: "_", with: " ")
    }

    private var label: String {
        [stateLabel, modeLabel].compactMap { value in
            let trimmed = value?.trimmed ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch normalizedState {
        case "starting", "running":
            return JazTheme.running
        case "idle":
            return JazTheme.ok
        case "failed", "error":
            return JazTheme.danger
        case "cancelled":
            return JazTheme.ink3
        default:
            return currentModeID.isEmpty ? JazTheme.ink3 : JazTheme.primary
        }
    }

    var body: some View {
        if visible {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(label)
                    .lineLimit(1)
            }
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(JazTheme.ink2)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(JazTheme.bg))
            .overlay(
                Capsule()
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
            .accessibilityLabel("Agent state \(label)")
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
