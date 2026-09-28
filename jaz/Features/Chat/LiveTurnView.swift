// Live turn rendering: the streaming in-flight turn view plus its live tool
// blocks and attachment chips. Extracted from the former TranscriptComponents
// grab-bag.

import SwiftUI

struct LiveTurnView: View {
    var live: LiveTurn
    var showsUser = true
    var userFindID: String
    var assistantFindID: String
    var userFindHighlight: TextFindHighlight?
    var assistantFindHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let liveAttachmentFindHighlight = userFindHighlight?.offset(
                by: TextFindHighlighter.occurrenceCount(in: live.user, highlight: userFindHighlight)
            )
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
            if showsUser {
                HStack(spacing: 0) {
                    Spacer(minLength: userMessageLeadingGutter)
                    VStack(alignment: .leading, spacing: 6) {
                        MentionText(text: live.user, findHighlight: userFindHighlight)
                        LiveAttachmentChips(
                            attachments: live.attachments,
                            findHighlight: liveAttachmentFindHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                            .fill(JazTheme.surface2)
                    )
                    .messageContextMenu(text: live.user, isUser: true)
                }
                .id(userFindID)
            }
            VStack(alignment: .leading, spacing: 8) {
                ThinkingDisclosure(
                    text: live.reasoning,
                    pending: true,
                    findHighlight: assistantFindHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                if !live.assistant.trimmed.isEmpty {
                    StreamingMarkdownText(
                        chunks: live.assistantMarkdownChunks,
                        tail: live.assistantMarkdownTail,
                        findHighlight: liveAssistantFindHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .messageContextMenu(text: live.assistant)
                } else if live.error == nil {
                    Text("Thinking…")
                        .font(JazFont.ui(16))
                        .foregroundStyle(JazTheme.ink3)
                        .liveShimmer()
                }
                ToolDisplayRows(
                    groups: liveToolRows,
                    active: true,
                    findHighlight: liveToolFindHighlight,
                    onOpenWebURL: onOpenWebURL,
                    onArtifactPrompt: onArtifactPrompt
                )
                if let error = live.error {
                    ErrorNotice(message: error, findHighlight: liveErrorFindHighlight)
                }
            }
            .id(assistantFindID)
        }
    }
}

private struct LiveAttachmentChips: View {
    var attachments: [LiveAttachment]
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        let items = attachmentItems
        if !items.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(items) { attachment in
                    AttachmentActionChip(
                        name: attachment.name,
                        detail: attachment.detail,
                        uri: attachment.uri,
                        serverPath: attachment.serverPath,
                        uploading: attachment.uploading,
                        findHighlight: attachment.findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
        }
    }

    private var attachmentItems: [LiveAttachmentChipFindItem] {
        var offset = 0
        return attachments.map { attachment in
            let detail = attachment.uploading ? "Uploading" : attachment.size.map(formatSize) ?? ""
            let item = LiveAttachmentChipFindItem(
                id: attachment.id,
                name: attachment.name,
                detail: detail,
                uri: attachment.uri,
                serverPath: attachment.serverPath,
                uploading: attachment.uploading,
                findHighlight: findHighlight?.offset(by: offset)
            )
            offset += TextFindHighlighter.occurrenceCount(in: attachment.name, highlight: findHighlight)
            offset += TextFindHighlighter.occurrenceCount(in: detail, highlight: findHighlight)
            return item
        }
    }
}

private struct LiveAttachmentChipFindItem: Identifiable, Hashable {
    var id: String
    var name: String
    var detail: String
    var uri: String?
    var serverPath: String?
    var uploading: Bool
    var findHighlight: TextFindHighlight?
}
