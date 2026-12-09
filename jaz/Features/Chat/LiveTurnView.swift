// Live turn rendering: the streaming in-flight turn view plus its live tool
// blocks and attachments. Exactly one element carries the live shimmer: the
// streaming thought, or the status line when nothing else is streaming.

import SwiftUI

struct LiveTurnView: View {
    var live: LiveTurn
    var assistantFindHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let search = assistantFindHighlight.map { _ in TranscriptFindContent(live: live) }
            let highlights = search?.highlights(assistantFindHighlight)
            let liveToolRows = ToolRendering.displayGroups(tools: live.tools)
            let streaming = live.isWorking
            let answering = !live.assistant.trimmed.isEmpty
            let toolRunning = live.tools.contains { $0.result == nil }
            let reasoningLive = streaming && !answering && live.tools.isEmpty && !live.reasoning.trimmed.isEmpty
            VStack(alignment: .leading, spacing: 8) {
                ThinkingDisclosure(
                    text: live.reasoning,
                    pending: reasoningLive,
                    findHighlight: highlights?.reasoning,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                if answering {
                    StreamingMarkdownText(
                        chunks: live.assistantMarkdown.chunks,
                        tail: live.assistantMarkdown.tail,
                        streaming: streaming,
                        findHighlight: highlights?.body,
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
                    findHighlight: nil,
                    onOpenWebURL: onOpenWebURL,
                    onArtifactPrompt: onArtifactPrompt
                )
                if streaming && !reasoningLive && (!answering || toolRunning) {
                    TranscriptStatusLabel(text: toolRunning ? "Working" : "Thinking")
                        .glidesBelowGrowingContent()
                }
                // A message the server never took says so beside itself.
                if let error = live.responseError {
                    ErrorNotice(message: error)
                }
                if let search {
                    TranscriptFindDetails(passages: search.details, highlight: highlights?.details)
                }
            }
        }
    }
}
