import SwiftUI

struct WorkSectionView: View {
    var items: [TimelineItem]
    var duration: TimeInterval
    var timeline: TimelineBuild
    var currentSessionID: String
    var activity: LiveActivity?
    var find = ThreadFindResults.empty
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }
    var itemActions: TimelineItemActions = .none

    @Environment(\.messageInteractions) private var messageActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    private var effectiveOpen: Bool {
        open || items.contains { find.matches.contains($0.id) } || containsReplyTarget
    }

    private var containsReplyTarget: Bool {
        guard let anchor = messageActions?.state.jump?.anchor else { return false }
        return items.contains { $0.messageAddress.matches(anchor) }
    }

    private var title: String {
        guard let activity else { return "Worked for \(formatDuration(duration))" }
        if let current = activity.current { return ToolRendering.presentation(for: current).label }
        return timeline.isThinking ? "Thinking" : "Working"
    }

    var body: some View {
        let label = title
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { open.toggle() }
            } label: {
                ActivityRowLabel(
                    title: label,
                    weight: .medium,
                    shimmers: activity != nil,
                    expandable: true,
                    open: effectiveOpen
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint("Toggle activity history")
            .accessibilityValue(effectiveOpen ? "Expanded" : "Collapsed")

            if effectiveOpen {
                let gaps = TranscriptRhythm.gaps(for: items)
                TranscriptHistoryStack(lazy: !items.contains { $0.id == find.target?.match.id }, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        TranscriptTimelineRow(
                            item: item,
                            timeline: timeline,
                            sessionID: currentSessionID,
                            active: activity?.activeIDs.contains(item.id) == true,
                            find: find,
                            errorAction: itemActions.errorAction(for: item.id),
                            onOpenSession: onOpenSession,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL,
                            onArtifactPrompt: onArtifactPrompt
                        )
                        .id(item.id)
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
}
