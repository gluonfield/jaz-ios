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
                        MarkdownText(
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
    var offset = 0
    return blocks.map { block in
        let item = ToolBlockFindItem(
            block: block,
            findHighlight: findHighlight?.offset(by: offset)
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
                        MarkdownText(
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
        [arguments.map(prettyJSON), result]
            .compactMap { $0 }
            .contains { containsFindQuery($0, highlight: findHighlight) }
    }

    private var effectiveOpen: Bool {
        open || revealForFind
    }

    var body: some View {
        let titleText = pending ? "\(title) running" : title
        let argumentsText = arguments.map(prettyJSON)
        let argumentsFindHighlight = findHighlight?.offset(
            by: TextFindHighlighter.occurrenceCount(in: titleText, highlight: findHighlight)
        )
        let resultFindHighlight = argumentsFindHighlight?.offset(
            by: TextFindHighlighter.occurrenceCount(in: argumentsText ?? "", highlight: argumentsFindHighlight)
        )
        VStack(alignment: .leading, spacing: 6) {
            DisclosureButton(
                title: titleText,
                open: effectiveOpen,
                disabled: details.isEmpty,
                findHighlight: findHighlight
            ) {
                withAnimation(.easeOut(duration: 0.16)) { open = !effectiveOpen }
            }
            if effectiveOpen, !details.isEmpty {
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

struct EventRow: View {
    var item: TimelineItem
    var timeline: TimelineBuild
    var currentSessionID: String
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    var body: some View {
        switch item {
        case let .event(event, _):
            VStack(alignment: .leading, spacing: 8) {
                if showsChildHeader {
                    ChildAgentHeader(event: event, findHighlight: findHighlight)
                }
                eventView(event)
            }
        case let .tools(calls, _, _):
            ToolRunSummary(calls: calls, active: active, findHighlight: findHighlight)
        case .message:
            EmptyView()
        }
    }

    private var showsChildHeader: Bool {
        timeline.eventHeaderIDs.contains(item.id)
    }

    @ViewBuilder
    private func eventView(_ event: SessionEvent) -> some View {
        if let permission = event.permission, event.type == "permission_request" {
            PermissionCard(
                event: event,
                permission: permission,
                resolution: timeline.permissionResolutions[permission.id],
                onOpenFileReference: onOpenFileReference,
                findHighlight: findHighlight
            )
        } else if let surface = SessionEventLogic.planSurface(from: event) {
            PlanCard(
                surface: surface,
                currentSessionID: currentSessionID,
                showsApprovalControls: false,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if event.type == "artifact", let artifact = event.artifact {
            ArtifactCard(
                artifact: artifact,
                onOpenURL: onOpenWebURL,
                onSendPrompt: onArtifactPrompt,
                findHighlight: findHighlight
            )
        } else if event.type == "acp_thought", let thought = event.acp?.thought {
            ThinkingDisclosure(
                text: thought,
                pending: SessionEventLogic.isACPStateRunning(event.acp?.state),
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if event.type == "acp_message", let content = event.content {
            ChildAgentMessage(
                event: event,
                content: content,
                showsInlineHeader: !showsChildHeader,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if let acp = event.acp,
                  acp.toolCalls?.isEmpty == false,
                  !SessionEventLogic.isParentChildACPEvent(event, pageSessionID: currentSessionID) {
            ToolRunSummary(calls: acp.toolCalls ?? [], active: active, findHighlight: findHighlight)
        } else if let acp = event.acp, acp.error?.isEmpty == false {
            ErrorNotice(message: acp.error ?? "Agent failed.", findHighlight: findHighlight)
        } else if let content = event.content, !content.trimmed.isEmpty {
            MarkdownText(
                text: content,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if let acp = event.acp,
                  SessionEventLogic.isACPStateRunning(acp.state),
                  acp.id != currentSessionID {
            ChildRunLink(event: event, findHighlight: findHighlight, onOpenSession: onOpenSession)
        }
    }
}

private struct ChildAgentHeader: View {
    var event: SessionEvent
    var findHighlight: TextFindHighlight?

    var body: some View {
        if let acp = event.acp {
            HStack(spacing: 6) {
                Text(highlightedInlineText(
                    agentDisplayName(acp.agent),
                    font: JazFont.mono(12, weight: .semibold),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))

                if let title = headerTitle(acp) {
                    Text("·")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                    Text(highlightedInlineText(
                        title,
                        font: JazFont.ui(12),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(1)
                }

                let relative = RelativeTime.string(from: event.at)
                if !relative.isEmpty {
                    Text("·")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                    Text(relative)
                        .font(JazFont.mono(12))
                        .foregroundStyle(JazTheme.ink3)
                        .monospacedDigit()
                }
            }
            .padding(.leading, 10)
            .accessibilityLabel(accessibilityLabel(acp))
        }
    }

    private func headerTitle(_ acp: ACPEvent) -> String? {
        let title = acp.title?.trimmed ?? ""
        if !title.isEmpty { return title }
        let slug = acp.slug.trimmed
        return slug.isEmpty ? nil : slug
    }

    private func accessibilityLabel(_ acp: ACPEvent) -> String {
        [agentDisplayName(acp.agent), headerTitle(acp), RelativeTime.string(from: event.at)]
            .compactMap { value in
                let text = value?.trimmed ?? ""
                return text.isEmpty ? nil : text
            }
            .joined(separator: ", ")
    }
}

private struct ChildRunLink: View {
    var event: SessionEvent
    var findHighlight: TextFindHighlight?
    var onOpenSession: (String) -> Void

    var body: some View {
        if let acp = event.acp {
            let label = "\(agentDisplayName(acp.agent)) is working on \(childLabel(acp))"
            Button {
                onOpenSession(acp.id)
            } label: {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(JazTheme.running)
                        .frame(width: 16, height: 16)

                    Text(highlightedInlineText(
                        label,
                        font: JazFont.mono(12),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(JazTheme.border, lineWidth: 0.5)
                )
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(label)
        }
    }

    private func childLabel(_ acp: ACPEvent) -> String {
        let title = acp.title?.trimmed ?? ""
        if !title.isEmpty { return title }
        let slug = acp.slug.trimmed
        return slug.isEmpty ? "child task" : slug
    }
}

private func agentDisplayName(_ value: String?) -> String {
    let slug = (value ?? "").trimmed
    if slug.isEmpty { return "Agent" }
    switch slug.lowercased().replacingOccurrences(of: "-", with: "_") {
    case "codex":
        return "Codex"
    case "claude":
        return "Claude"
    case "grok":
        return "Grok"
    default:
        return slug
            .split { $0 == "_" || $0 == "-" || $0 == " " }
            .map { part in
                part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
    }
}

private struct ChildAgentMessage: View {
    var event: SessionEvent
    var content: String
    var showsInlineHeader = true
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsInlineHeader, let acp = event.acp, acp.id != event.sessionID {
                Text(highlightedInlineText(
                    acp.title ?? acp.slug,
                    font: JazFont.mono(11, weight: .medium),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
            }
            MarkdownText(
                text: content,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(JazTheme.border)
                .frame(width: 1)
        }
    }
}

private struct ToolRunSummary: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?

    var body: some View {
        let groups = SessionEventLogic.toolCallGroups(calls)
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(groups) { group in
                    ToolGroupDisclosure(group: group, active: active, findHighlight: findHighlight)
                }
            }
        }
    }
}

private struct ToolGroupDisclosure: View {
    var group: ToolCallGroup
    var active = false
    var findHighlight: TextFindHighlight?
    @State private var open = false

    private var running: Bool {
        active && group.calls.contains { call in
            ["pending", "in_progress", "in-progress", "running"].contains(SessionEventLogic.normalized(call.status))
        }
    }

    private var revealForFind: Bool {
        group.calls.contains { call in
            containsFindQuery(callLabel(call), highlight: findHighlight)
        }
    }

    private var effectiveOpen: Bool {
        open || revealForFind
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { open = !effectiveOpen }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                    Text(highlightedInlineText(
                        group.label,
                        font: JazFont.mono(12),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(1)
                    if running {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(JazTheme.running)
                            .frame(width: 14, height: 14)
                    }
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(effectiveOpen ? "Collapse \(group.label)" : "Expand \(group.label)")

            if effectiveOpen {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(group.calls) { call in
                        Text(highlightedInlineText(
                            callLabel(call),
                            font: JazFont.mono(11),
                            color: JazTheme.ink2,
                            findHighlight: findHighlight
                        ))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(JazTheme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
                            )
                    }
                }
                .padding(.leading, 15)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func callLabel(_ call: ACPToolCall) -> String {
        if let status = call.status, !status.isEmpty {
            return "\(call.title ?? call.id) · \(status)"
        }
        return call.title ?? call.id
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
