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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13
    @State private var open = false

    private var effectiveOpen: Bool {
        open || forceOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Worked for \(formatDuration(duration))")
                        .font(JazFont.ui(labelSize, weight: .medium))
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.jazSystem(10, weight: .semibold))
                        .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(JazTheme.ink3)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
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
                        .padding(.top, gaps[index])
                    }
                }
                .padding(.bottom, 4)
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
