// Live turn rendering: the streaming in-flight turn view plus its live tool
// blocks and attachments. Exactly one element carries the live shimmer: the
// streaming thought, or the status line when nothing else is streaming.

import SwiftUI

struct LiveTurnView: View {
    var live: LiveTurn
    var assistantFindID: String
    var assistantFindHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let liveAssistantFindHighlight = assistantFindHighlight?.offset(
                by: TextFindHighlighter.occurrenceCount(in: live.reasoning, highlight: assistantFindHighlight)
            )
            let liveToolFindHighlight = liveAssistantFindHighlight?.offset(
                by: TextFindHighlighter.occurrenceCount(in: live.assistant, highlight: liveAssistantFindHighlight)
            )
            let liveToolRows = ToolRendering.displayGroups(tools: live.tools)
            let liveErrorFindHighlight = liveToolFindHighlight?.offset(
                by: TextFindHighlighter.occurrenceCount(
                    in: ToolRendering.searchableText(groups: liveToolRows),
                    highlight: liveToolFindHighlight
                )
            )
            let streaming = live.isWorking
            let answering = !live.assistant.trimmed.isEmpty
            let toolRunning = live.tools.contains { $0.result == nil }
            let reasoningLive = streaming && !answering && live.tools.isEmpty && !live.reasoning.trimmed.isEmpty
            VStack(alignment: .leading, spacing: 8) {
                ThinkingDisclosure(
                    text: live.reasoning,
                    pending: reasoningLive,
                    findHighlight: assistantFindHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                if answering {
                    StreamingMarkdownText(
                        chunks: live.assistantMarkdown.chunks,
                        tail: live.assistantMarkdown.tail,
                        streaming: streaming,
                        findHighlight: liveAssistantFindHighlight,
                        documentCards: true,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .environment(\.messageText, live.assistant)
                    .messageInteractions(MessageInteractionTarget(role: .assistant, text: live.assistant))
                }
                ToolDisplayRows(
                    groups: liveToolRows,
                    active: true,
                    findHighlight: liveToolFindHighlight,
                    onOpenWebURL: onOpenWebURL,
                    onArtifactPrompt: onArtifactPrompt
                )
                if streaming && !reasoningLive && (!answering || toolRunning) {
                    TranscriptStatusLabel(text: toolRunning ? "Working" : "Thinking")
                        .glidesBelowGrowingContent()
                }
                // A message the server never took says so beside itself.
                if let error = live.responseError {
                    ErrorNotice(message: error, findHighlight: liveErrorFindHighlight)
                }
            }
            .id(assistantFindID)
        }
    }
}
