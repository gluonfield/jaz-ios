import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Mirrors the frontend `Bubble`: `rounded-card bg-surface px-3.5 py-2.5` with a
// leading gutter so the bubble can't fill the full row.
let userMessageLeadingGutter: CGFloat = 24

struct MessageBubble: View {
    var message: ChatMessage
    var sessionID: String?
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    private var text: String {
        let blockText = message.blocks
            .filter { $0.type == "text" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return blockText.isEmpty ? message.content : blockText
    }

    private var reasoning: String {
        let blockText = message.blocks
            .filter { $0.type == "reasoning" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return blockText.isEmpty ? (message.reasoning ?? "") : blockText
    }

    var body: some View {
        switch message.role {
        case "user":
            let attachmentFindHighlight = findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(in: text, highlight: findHighlight))
            HStack(spacing: 0) {
                Spacer(minLength: userMessageLeadingGutter)
                VStack(alignment: .leading, spacing: 6) {
                    MentionText(text: text, fontSize: 16, findHighlight: findHighlight)
                    AttachmentChips(
                        blocks: message.blocks,
                        findHighlight: attachmentFindHighlight,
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
                .messageContextMenu(text: text, isUser: true)
            }
        case "assistant":
            let bodyFindHighlight = findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(in: reasoning, highlight: findHighlight))
            let toolFindHighlight = bodyFindHighlight?.offset(by: TextFindHighlighter.occurrenceCount(in: text, highlight: bodyFindHighlight))
            let toolRows = ToolRendering.displayGroups(blocks: message.blocks)
            VStack(alignment: .leading, spacing: 8) {
                ThinkingDisclosure(
                    text: reasoning,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                if !text.trimmed.isEmpty {
                    BoundedMarkdownText(
                        text: text,
                        findHighlight: bodyFindHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .messageContextMenu(text: text)
                }
                ToolDisplayRows(
                    groups: toolRows,
                    findHighlight: toolFindHighlight,
                    onOpenWebURL: onOpenWebURL,
                    onArtifactPrompt: onArtifactPrompt
                )
            }
            .frame(maxWidth: 720, alignment: .leading)
        default:
            EmptyView()
        }
    }

}

private struct AttachmentChips: View {
    var blocks: [MessageBlock]
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        let attachments = attachmentItems
        if !attachments.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(attachments) { attachment in
                    AttachmentActionChip(
                        name: attachment.name,
                        detail: attachment.detail,
                        uri: attachment.uri,
                        serverPath: attachment.serverPath,
                        uploading: false,
                        findHighlight: attachment.findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
        }
    }

    private var attachmentItems: [AttachmentChipFindItem] {
        var offset = 0
        return blocks
            .filter { $0.type == "attachment" }
            .map { block in
                let name = block.name ?? block.id ?? "attachment"
                let detail = block.size.map(formatSize) ?? ""
                let item = AttachmentChipFindItem(
                    id: block.stableID,
                    name: name,
                    detail: detail,
                    uri: block.uri,
                    serverPath: block.serverPath,
                    findHighlight: findHighlight?.offset(by: offset)
                )
                offset += TextFindHighlighter.occurrenceCount(in: name, highlight: findHighlight)
                offset += TextFindHighlighter.occurrenceCount(in: detail, highlight: findHighlight)
                return item
            }
    }
}

private struct AttachmentChipFindItem: Identifiable, Hashable {
    var id: String
    var name: String
    var detail: String
    var uri: String?
    var serverPath: String?
    var findHighlight: TextFindHighlight?
}

struct AttachmentActionChip: View {
    @Environment(ToastStore.self) private var toastStore

    var name: String
    var detail: String
    var uri: String?
    var serverPath: String?
    var uploading: Bool
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var fileReference: FileReference? {
        locationCandidates.compactMap { FileReferenceParser.parse($0) }.first
    }

    private var webURL: URL? {
        locationCandidates.compactMap { candidate -> URL? in
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  ["http", "https", "jaz"].contains(scheme)
            else { return nil }
            return url
        }
        .first
    }

    private var copyLocation: String? {
        locationCandidates.first
    }

    private var locationCandidates: [String] {
        [serverPath, uri]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        chipContent
            .frame(minHeight: 40)
            .contentShape(Capsule())
            .onTapGesture {
                openPrimaryTarget()
            }
            .contextMenu {
                if let fileReference {
                    Button {
                        onOpenFileReference(fileReference)
                    } label: {
                        Label("Open file", systemImage: "doc.text.magnifyingglass")
                    }
                }

                if let webURL {
                    Button {
                        onOpenWebURL(webURL)
                    } label: {
                        Label(webURL.scheme?.lowercased() == "jaz" ? "Open link" : "Open URL", systemImage: "safari")
                    }
                }

                if let copyLocation {
                    Button {
                        UIPasteboard.general.string = copyLocation
                        toastStore.show("Copied attachment location", style: .success)
                    } label: {
                        Label("Copy location", systemImage: "doc.on.doc")
                    }
                }

                Button {
                    UIPasteboard.general.string = name
                    toastStore.show("Copied attachment name", style: .success)
                } label: {
                    Label("Copy name", systemImage: "textformat")
                }
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint)
    }

    private var chipContent: some View {
        HStack(spacing: 5) {
            Image(systemName: "doc")
                .font(.jazSystem(11, weight: .medium))
                .foregroundStyle(JazTheme.primary)
            Text(highlightedInlineText(
                name,
                font: JazFont.ui(11, weight: .medium),
                color: JazTheme.ink,
                findHighlight: findHighlight
            ))
                .lineLimit(1)
                .liveShimmer(active: uploading, color: JazTheme.ink)
            if !detail.trimmed.isEmpty {
                Text(highlightedInlineText(
                    detail,
                    font: JazFont.ui(10),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
                    .liveShimmer(active: uploading)
            }
        }
        .padding(.horizontal, 10)
        .background(Capsule().fill(JazTheme.bg))
    }

    private var accessibilityLabel: String {
        let parts = [name, detail].filter { !$0.trimmed.isEmpty }
        return parts.isEmpty ? "Attachment" : parts.joined(separator: ", ")
    }

    private var accessibilityHint: String {
        if fileReference != nil { return "Opens the file reader" }
        if webURL != nil { return "Opens the link preview" }
        return "Shows attachment actions"
    }

    private func openPrimaryTarget() {
        if let fileReference {
            onOpenFileReference(fileReference)
            return
        }
        if let webURL {
            onOpenWebURL(webURL)
        }
    }
}

func formatSize(_ size: Int) -> String {
    if size < 1024 { return "\(size) B" }
    if size < 1024 * 1024 { return "\(size / 1024) KB" }
    let mb = Double(size) / Double(1024 * 1024)
    return String(format: "%.1f MB", mb)
}
