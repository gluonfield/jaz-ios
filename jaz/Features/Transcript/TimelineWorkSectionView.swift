import SwiftUI

struct WorkSectionView: View {
    var items: [TimelineItem]
    var duration: TimeInterval
    var timeline: TimelineBuild
    var currentSessionID: String
    var active = false
    var forceOpen = false
    var findQuery = ""
    var findMatches: Set<String> = []
    var activeFindMatch: FindMatch?
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }
    var itemActions: TimelineItemActions = .none

    @State private var open = false

    private var effectiveOpen: Bool {
        open || forceOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.jazSystem(10, weight: .bold))
                        .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                    Text("Worked for \(formatDuration(duration))")
                        .font(JazFont.ui(12, weight: .medium))
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(effectiveOpen ? "Collapse work details" : "Expand work details")

            if effectiveOpen {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(items) { item in
                        switch item {
                        case let .message(message):
                            MessageBubble(
                                message: message,
                                sessionID: currentSessionID,
                                findHighlight: textFindHighlight(for: findState(for: item.id), itemID: item.id),
                                onOpenFileReference: onOpenFileReference,
                                onOpenWebURL: onOpenWebURL,
                                onArtifactPrompt: onArtifactPrompt
                            )
                            .modifier(FindMatchHighlight(state: findState(for: item.id)))
                            .id(item.id)
                        case .event, .tools:
                            EventRow(
                                item: item,
                                timeline: timeline,
                                currentSessionID: currentSessionID,
                                active: active,
                                findHighlight: textFindHighlight(for: findState(for: item.id), itemID: item.id),
                                onOpenSession: onOpenSession,
                                onOpenFileReference: onOpenFileReference,
                                onOpenWebURL: onOpenWebURL,
                                onArtifactPrompt: onArtifactPrompt,
                                errorAction: itemActions.errorAction(for: item.id)
                            )
                            .modifier(FindMatchHighlight(state: findState(for: item.id)))
                            .id(item.id)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(1, Int(seconds.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(remainingSeconds)s" }
        return "\(remainingSeconds)s"
    }

    private func findState(for id: String) -> FindMatchState {
        guard findMatches.contains(id) else { return .none }
        return id == activeFindMatch?.id ? .active : .passive
    }

    private func textFindHighlight(for state: FindMatchState, itemID: String) -> TextFindHighlight? {
        let query = findQuery.trimmed
        guard state != .none, !query.isEmpty else { return nil }
        let activeOccurrence = state == .active && activeFindMatch?.id == itemID ? activeFindMatch?.occurrence : nil
        return TextFindHighlight(query: query, active: state == .active, activeOccurrence: activeOccurrence)
    }
}
