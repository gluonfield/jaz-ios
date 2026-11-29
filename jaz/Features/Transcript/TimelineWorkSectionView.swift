import SwiftUI

struct WorkSectionView: View {
    var items: [TimelineItem]
    var duration: TimeInterval
    var timeline: TimelineBuild
    var currentSessionID: String
    var forceOpen = false
    var findQuery = ""
    var findMatches: Set<String> = []
    var activeFindMatch: FindMatch?
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }
    var itemActions: TimelineItemActions = .none

    @Environment(\.messageInteractions) private var messageActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    private var effectiveOpen: Bool {
        open || forceOpen || containsReplyTarget
    }

    private var containsReplyTarget: Bool {
        guard let anchor = messageActions?.state.jump?.anchor else { return false }
        return items.contains { $0.messageAddress.matches(anchor) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { open.toggle() }
            } label: {
                ActivityRowLabel(
                    title: "Worked for \(formatDuration(duration))",
                    weight: .medium,
                    expandable: true,
                    open: effectiveOpen
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Worked for \(formatDuration(duration))")
            .accessibilityValue(effectiveOpen ? "Expanded" : "Collapsed")

            if effectiveOpen {
                let gaps = TranscriptRhythm.gaps(for: items)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Group {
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
                            case .event, .tools, .app, .compaction:
                                EventRow(
                                    item: item,
                                    timeline: timeline,
                                    currentSessionID: currentSessionID,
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
                        .padding(.top, gaps[index])
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
        .onChange(of: containsReplyTarget, initial: true) { _, contains in
            if contains { open = true }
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
