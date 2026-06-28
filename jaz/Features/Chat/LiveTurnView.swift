// Live turn rendering: the streaming in-flight turn view plus its live tool
// blocks and attachment chips. Extracted from the former TranscriptComponents
// grab-bag.

import SwiftUI

struct LiveTurnView: View {
    var live: LiveTurn
    var userFindID: String?
    var assistantFindID: String?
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
            let liveVisibleTools = live.tools.filter(\.isVisibleTool)
            let liveToolItems = liveToolFindItems(tools: liveVisibleTools, findHighlight: liveToolFindHighlight)
            let liveErrorFindHighlight = liveToolFindHighlight?.offset(
                by: liveToolOccurrenceCount(tools: liveVisibleTools, highlight: liveToolFindHighlight)
            )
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
                } else if live.error == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.running)
                        Text("Waiting for response")
                            .font(JazFont.mono(12))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
                ForEach(liveToolItems) { item in
                    LiveToolBlockView(
                        tool: item.tool,
                        findHighlight: item.findHighlight,
                        onOpenWebURL: onOpenWebURL,
                        onArtifactPrompt: onArtifactPrompt
                    )
                }
                if let error = live.error {
                    ErrorNotice(message: error, findHighlight: liveErrorFindHighlight)
                }
            }
            .id(assistantFindID)
        }
        .id(userFindID)
    }
}

private extension LiveTool {
    var isVisibleTool: Bool {
        !ToolRendering.isHiddenToolName(name)
    }
}

private struct LiveToolFindItem: Identifiable, Hashable {
    var tool: LiveTool
    var findHighlight: TextFindHighlight?

    var id: String {
        tool.id
    }
}

private func liveToolFindItems(tools: [LiveTool], findHighlight: TextFindHighlight?) -> [LiveToolFindItem] {
    guard let findHighlight else {
        return tools.map { tool in
            LiveToolFindItem(tool: tool, findHighlight: nil)
        }
    }

    var offset = 0
    return tools.map { tool in
        let item = LiveToolFindItem(
            tool: tool,
            findHighlight: findHighlight.offset(by: offset)
        )
        offset += TextFindHighlighter.occurrenceCount(
            in: liveToolSearchableText(tool),
            highlight: findHighlight
        )
        return item
    }
}

private func liveToolOccurrenceCount(tools: [LiveTool], highlight: TextFindHighlight?) -> Int {
    tools.reduce(0) { partial, tool in
        partial + TextFindHighlighter.occurrenceCount(in: liveToolSearchableText(tool), highlight: highlight)
    }
}

private func liveToolSearchableText(_ tool: LiveTool) -> String {
    ToolRendering.visibleToolSearchableText(
        name: tool.name,
        arguments: tool.arguments,
        result: tool.result,
        pending: tool.result == nil
    )
}

private struct LiveToolBlockView: View {
    var tool: LiveTool
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void

    var body: some View {
        if ToolRendering.isArtifactToolName(tool.name) {
            if let artifact = ToolRendering.artifact(fromArguments: tool.arguments) {
                ArtifactCard(
                    artifact: artifact,
                    pending: tool.result == nil,
                    executionError: ToolRendering.artifactError(fromResult: tool.result),
                    onOpenURL: onOpenWebURL,
                    onSendPrompt: onArtifactPrompt,
                    findHighlight: findHighlight
                )
            } else {
                ErrorNotice(message: "Could not render artifact: invalid visualize:show_widget input.")
            }
        } else {
            ToolCallDisclosure(
                title: tool.name,
                arguments: tool.arguments,
                result: tool.result,
                pending: tool.result == nil,
                findHighlight: findHighlight
            )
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
