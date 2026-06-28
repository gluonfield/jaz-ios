import SwiftUI
import UniformTypeIdentifiers
import WebKit

private let thinkingDisclosureMaxHeight: CGFloat = 288
// Mirrors the frontend `Bubble`: `rounded-card bg-surface px-3.5 py-2.5` with a
// leading gutter so the bubble can't fill the full row.
let userMessageLeadingGutter: CGFloat = 24

struct MessageBubble: View {
    @Environment(ToastStore.self) private var toastStore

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
                messageContextMenu {
                    VStack(alignment: .leading, spacing: 6) {
                        MentionText(text: text, findHighlight: findHighlight)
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
                }
            }
        case "assistant":
            let bodyFindHighlight = findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(in: reasoning, highlight: findHighlight))
            let toolFindHighlight = bodyFindHighlight?.offset(by: TextFindHighlighter.occurrenceCount(in: text, highlight: bodyFindHighlight))
            let toolItems = toolBlockFindItems(
                blocks: message.blocks.filter(\.isVisibleToolBlock),
                findHighlight: toolFindHighlight
            )
            messageContextMenu {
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
                    }
                    ForEach(toolItems) { item in
                        ToolBlockView(
                            block: item.block,
                            findHighlight: item.findHighlight,
                            onOpenWebURL: onOpenWebURL,
                            onArtifactPrompt: onArtifactPrompt
                        )
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func messageContextMenu<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let copyText = text.trimmed
        let link = messageLink
        if copyText.isEmpty && link == nil {
            content()
        } else {
            content()
                .contextMenu {
                    if !copyText.isEmpty {
                        Button {
                            UIPasteboard.general.string = copyText
                            toastStore.show("Copied message", style: .success)
                        } label: {
                            Label("Copy message", systemImage: "doc.on.doc")
                        }
                    }

                    if let link {
                        Button {
                            UIPasteboard.general.string = link
                            toastStore.show("Copied message link", style: .success)
                        } label: {
                            Label("Copy message link", systemImage: "link")
                        }
                    }
                }
        }
    }

    private var messageLink: String? {
        guard let sessionID = sessionID?.trimmed, !sessionID.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "jaz"
        components.host = "sessions"
        components.path = "/\(sessionID)"
        components.queryItems = [URLQueryItem(name: "message", value: String(message.seq))]
        return components.url?.absoluteString
    }
}

private extension MessageBlock {
    var isVisibleToolBlock: Bool {
        type == "tool" && !ToolRendering.isHiddenToolName(name)
    }
}

private struct ToolBlockFindItem: Identifiable, Hashable {
    var block: MessageBlock
    var findHighlight: TextFindHighlight?

    var id: String {
        block.stableID
    }
}

private func toolBlockFindItems(blocks: [MessageBlock], findHighlight: TextFindHighlight?) -> [ToolBlockFindItem] {
    guard let findHighlight else {
        return blocks.map { block in
            ToolBlockFindItem(block: block, findHighlight: nil)
        }
    }

    var offset = 0
    return blocks.map { block in
        let item = ToolBlockFindItem(
            block: block,
            findHighlight: findHighlight.offset(by: offset)
        )
        offset += TextFindHighlighter.occurrenceCount(
            in: ToolRendering.visibleToolSearchableText(
                name: block.name,
                arguments: block.inputJSON,
                result: block.result,
                pending: block.result?.trimmed.isEmpty != false
            ),
            highlight: findHighlight
        )
        return item
    }
}

private struct ToolBlockView: View {
    var block: MessageBlock
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void

    var body: some View {
        if ToolRendering.isArtifactToolName(block.name) {
            if let artifact = ToolRendering.artifact(fromArguments: block.inputJSON) {
                ArtifactCard(
                    artifact: artifact,
                    pending: block.result == nil || block.result == "",
                    executionError: ToolRendering.artifactError(fromResult: block.result),
                    onOpenURL: onOpenWebURL,
                    onSendPrompt: onArtifactPrompt,
                    findHighlight: findHighlight
                )
            } else {
                ErrorNotice(message: "Could not render artifact: invalid visualize:show_widget input.")
            }
        } else {
            ToolCallDisclosure(
                title: block.name ?? "tool",
                arguments: block.inputJSON,
                result: block.result,
                pending: block.result == nil || block.result == "",
                findHighlight: findHighlight
            )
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
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(JazTheme.primary)
            Text(highlightedInlineText(
                name,
                font: JazFont.ui(11, weight: .medium),
                color: JazTheme.ink,
                findHighlight: findHighlight
            ))
                .lineLimit(1)
            if !detail.trimmed.isEmpty {
                Text(highlightedInlineText(
                    detail,
                    font: JazFont.ui(10),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
            }
            if uploading {
                ProgressView()
                    .controlSize(.mini)
                    .tint(JazTheme.primary)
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

func highlightedInlineText(
    _ text: String,
    font: Font,
    color: Color,
    findHighlight: TextFindHighlight?
) -> AttributedString {
    var attributed = AttributedString(text)
    attributed.font = font
    attributed.foregroundColor = color
    TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
    return attributed
}

func containsFindQuery(_ text: String, highlight: TextFindHighlight?) -> Bool {
    guard let query = highlight?.query.trimmed, !query.isEmpty else { return false }
    return text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}

func findSnippet(in text: String, query: String, context: Int) -> String? {
    let trimmedQuery = query.trimmed
    guard !trimmedQuery.isEmpty,
          let range = text.range(of: trimmedQuery, options: [.caseInsensitive, .diacriticInsensitive]) else {
        return nil
    }

    let lower = text.index(range.lowerBound, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
    let upper = text.index(range.upperBound, offsetBy: context, limitedBy: text.endIndex) ?? text.endIndex
    let prefix = lower > text.startIndex ? "..." : ""
    let suffix = upper < text.endIndex ? "..." : ""
    return prefix + String(text[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
}

struct ThinkingDisclosure: View {
    var text: String
    var pending = false
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    @State private var open = false

    private var revealForFind: Bool {
        containsFindQuery(text, highlight: findHighlight)
    }

    private var effectiveOpen: Bool {
        open || revealForFind
    }

    var body: some View {
        let trimmed = text.trimmed
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                DisclosureButton(title: pending ? "Thinking live" : "Thinking", open: effectiveOpen) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        open = !effectiveOpen
                    }
                }
                if effectiveOpen {
                    ScrollView([.vertical]) {
                        BoundedMarkdownText(
                            text: trimmed,
                            fontSize: 12,
                            findHighlight: findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                        .padding(10)
                    }
                    .frame(maxHeight: thinkingDisclosureMaxHeight)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .fill(JazTheme.surface)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

struct ToolCallDisclosure: View {
    var title: String
    var arguments: String?
    var result: String?
    var pending = false
    var findHighlight: TextFindHighlight?
    @State private var open = false

    private var revealForFind: Bool {
        guard findHighlight != nil else { return false }
        return [arguments.map(prettyJSON), result]
            .compactMap { $0 }
            .contains { containsFindQuery($0, highlight: findHighlight) }
    }

    private var effectiveOpen: Bool {
        open || revealForFind
    }

    var body: some View {
        let titleText = pending ? "\(title) running" : title
        let showDetails = effectiveOpen && !details.isEmpty
        let argumentsText = showDetails ? arguments.map(prettyJSON) : nil
        let argumentsFindHighlight = showDetails ? findHighlight?.offset(
            by: TextFindHighlighter.occurrenceCount(in: titleText, highlight: findHighlight)
        ) : nil
        let resultFindHighlight = showDetails ? argumentsFindHighlight?.offset(
            by: TextFindHighlighter.occurrenceCount(in: argumentsText ?? "", highlight: argumentsFindHighlight)
        ) : nil
        VStack(alignment: .leading, spacing: 6) {
            DisclosureButton(
                title: titleText,
                open: effectiveOpen,
                disabled: details.isEmpty,
                findHighlight: findHighlight
            ) {
                withAnimation(.easeOut(duration: 0.16)) { open = !effectiveOpen }
            }
            if showDetails {
                VStack(alignment: .leading, spacing: 0) {
                    if let argumentsText, !argumentsText.isEmpty {
                        PreBlock(text: argumentsText, findHighlight: argumentsFindHighlight)
                    }
                    if let result, !result.isEmpty {
                        if arguments?.isEmpty == false {
                            Divider().overlay(JazTheme.border)
                        }
                        PreBlock(text: result, findHighlight: resultFindHighlight)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(JazTheme.border, lineWidth: 0.5)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var details: String {
        [arguments, result].compactMap { $0 }.joined()
    }

    private func prettyJSON(_ raw: String) -> String {
        ToolRendering.displayJSON(raw)
    }
}

private struct DisclosureButton: View {
    var title: String
    var open: Bool
    var disabled = false
    var findHighlight: TextFindHighlight?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .opacity(disabled ? 0.35 : 1)
                Text(highlightedInlineText(
                    title,
                    font: JazFont.mono(12),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(disabled ? title : (open ? "Collapse \(title)" : "Expand \(title)"))
    }
}

private struct PreBlock: View {
    var text: String
    var findHighlight: TextFindHighlight?
    @State private var copied = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView([.horizontal, .vertical]) {
                Text(renderedText)
                    .textSelection(.enabled)
                    .padding(10)
                    .padding(.trailing, 34)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            Button {
                UIPasteboard.general.string = text
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(JazTheme.surface2))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(copied ? "Copied tool detail" : "Copy tool detail")
            .padding(6)
        }
        .frame(maxHeight: 220)
        .background(JazTheme.bg)
    }

    private var renderedText: AttributedString {
        var attributed = AttributedString(text)
        attributed.font = JazFont.mono(12)
        attributed.foregroundColor = JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

func formatSize(_ size: Int) -> String {
    if size < 1024 { return "\(size) B" }
    if size < 1024 * 1024 { return "\(size / 1024) KB" }
    let mb = Double(size) / Double(1024 * 1024)
    return String(format: "%.1f MB", mb)
}
