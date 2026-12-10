import SwiftUI

/// The same row draws in the main transcript and inside a work disclosure.
struct TranscriptTimelineRow: View {
    var item: TimelineItem
    var timeline: TimelineBuild
    var sessionID: String
    var active = false
    var find: ThreadFindResults
    var errorAction: ErrorNoticeAction?
    var onOpenSession: (String) -> Void
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void

    var body: some View {
        row(highlight: find.highlight(for: item.id))
            .modifier(FindMatchHighlight(state: find.state(for: item.id)))
    }

    @ViewBuilder
    private func row(highlight: TextFindHighlight?) -> some View {
        switch item {
        case let .message(message):
            MessageBubble(
                message: message,
                sessionID: sessionID,
                findHighlight: highlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL,
                onArtifactPrompt: onArtifactPrompt
            )
        case .event, .tools, .app, .compaction:
            EventRow(
                item: item,
                timeline: timeline,
                currentSessionID: sessionID,
                active: active,
                findHighlight: highlight,
                onOpenSession: onOpenSession,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL,
                onArtifactPrompt: onArtifactPrompt,
                errorAction: errorAction
            )
        }
    }
}
