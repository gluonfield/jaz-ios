import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Mirrors the frontend `Bubble`: `rounded-bubble bg-surface px-3.5 py-2.5` with a
// leading gutter so the bubble can't fill the full row.
let userMessageLeadingGutter: CGFloat = 24

struct MessageBubble: View {
    var message: ChatMessage
    var sessionID: String?
    var findHighlight: TextFindHighlight?
    var showsAdditionalSources = false
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    @Environment(\.sentMessageDeliveries) private var deliveries

    private var text: String {
        message.displayText
    }

    var body: some View {
        let search = findHighlight.map { _ in TranscriptFindContent(message: message) }
        let highlights = search?.highlights(findHighlight)
        switch message.role {
        case "user":
            UserMessageView(
                text: text,
                attachments: message.blocks
                    .filter { $0.type == "attachment" }
                    .map { block in
                        var item = MessageAttachmentItem(block: block)
                        item.uploading = message.uploadingAttachmentIDs.contains(item.id)
                        return item
                    },
                projectedImages: message.blocks
                    .filter { $0.type == "image" }
                    .compactMap(\.image),
                sessionID: sessionID,
                findHighlight: highlights?.body,
                findDetails: search.map { TranscriptFindDetails(passages: $0.details, highlight: highlights?.details) },
                address: message.messageAddress,
                reply: message.reply,
                delivery: deliveries[message],
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
            .equatable()
        case "assistant":
            let toolRows = ToolRendering.displayGroups(blocks: message.blocks)
            let projectedImages = message.blocks
                .filter { $0.type == "image" }
                .compactMap(\.image)
            VStack(alignment: .leading, spacing: 8) {
                ThinkingDisclosure(
                    text: message.displayReasoning,
                    findHighlight: highlights?.reasoning,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                VStack(alignment: .leading, spacing: 8) {
                    if text.contains(where: { !$0.isWhitespace }) {
                        BoundedMarkdownText(
                            text: text,
                            findHighlight: highlights?.body,
                            documentCards: true,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                        .environment(\.messageText, text)
                    }
                    if !projectedImages.isEmpty {
                        ProjectedImagesView(
                            images: projectedImages,
                            sessionID: sessionID,
                            alignment: .leading
                        )
                    }
                }
                .messageInteractions(
                    MessageInteractionTarget(address: message.messageAddress, role: .assistant, text: text),
                    quote: message.reply
                )
                if showsAdditionalSources {
                    additionalSourcesMenu
                }
                ToolDisplayRows(
                    groups: toolRows,
                    onOpenWebURL: onOpenWebURL,
                    onArtifactPrompt: onArtifactPrompt
                )
                if let search {
                    TranscriptFindDetails(passages: search.details, highlight: highlights?.details)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var additionalSourcesMenu: some View {
        let sources = ProjectedCitation.additionalSources(message.blocks.flatMap { $0.citations ?? [] }, markdown: text)
        if !sources.isEmpty {
            Menu {
                ForEach(sources, id: \.url) { source in
                    if let url = source.webURL {
                        Button(source.displayLabel) { onOpenWebURL(url) }
                    }
                }
            } label: {
                Label("Sources", systemImage: "link").font(.footnote)
            }
            .foregroundStyle(JazTheme.ink2)
        }
    }

}

struct AttachmentActionChip: View {
    @Environment(ToastStore.self) private var toastStore

    var name: String
    var detail: String
    var uri: String?
    var serverPath: String?
    /// The upload the file is still arriving by, if it is.
    var uploadID: String?
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var uploading: Bool { uploadID != nil }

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
            if let uploadID {
                SentUploadProgress(uploadID: uploadID, diameter: 11, lineWidth: 1.5, tint: JazTheme.ink3)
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

nonisolated func formatSize(_ size: Int) -> String {
    if size < 1024 { return "\(size) B" }
    if size < 1024 * 1024 { return "\(size / 1024) KB" }
    let mb = Double(size) / Double(1024 * 1024)
    return String(format: "%.1f MB", mb)
}
