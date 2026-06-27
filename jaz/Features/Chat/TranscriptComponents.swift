import SwiftUI
import UniformTypeIdentifiers
import WebKit

private let artifactPreviewMinHeight: CGFloat = 180
private let artifactInlineMaxHeight: CGFloat = 520
private let artifactSheetInitialHeight: CGFloat = 320
private let thinkingDisclosureMaxHeight: CGFloat = 288
// Mirrors the frontend `Bubble`: `rounded-card bg-surface px-3.5 py-2.5` with a
// leading gutter so the bubble can't fill the full row.
private let userMessageLeadingGutter: CGFloat = 24
private let collapsedPlanEntryLimit = 8
private let collapsedPlanExplanationLimit = 900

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

private struct AttachmentActionChip: View {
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

private func highlightedInlineText(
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

private func containsFindQuery(_ text: String, highlight: TextFindHighlight?) -> Bool {
    guard let query = highlight?.query.trimmed, !query.isEmpty else { return false }
    return text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}

private func findSnippet(in text: String, query: String, context: Int) -> String? {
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

struct PlanCard: View {
    @Environment(StreamCoordinator.self) private var streams
    var surface: PlanSurface
    var currentSessionID: String
    var showsApprovalControls = true
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @State private var clarification = ""
    @State private var pending = false
    @State private var error: String?
    @State private var expanded = false

    private var revealForFind: Bool {
        findHighlight?.query.trimmed.isEmpty == false
    }

    private var effectiveExpanded: Bool {
        expanded || revealForFind
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(surface.title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Spacer()
                if progressTotal > 0 {
                    Text("\(progressDone)/\(progressTotal)")
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .monospacedDigit()
                }
            }

            planBody

            if shouldCollapse {
                PlanCollapseButton(
                    expanded: effectiveExpanded,
                    hiddenCount: max(0, surface.entries.count - collapsedPlanEntryLimit)
                ) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        expanded = !effectiveExpanded
                    }
                }
            }

            if showsApprovalControls, surface.awaitingApproval, let approvalID = surface.approvalSessionID {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button {
                            Task { await sendApproval(to: approvalID) }
                        } label: {
                            Label("Implement plan", systemImage: "checkmark")
                                .font(JazFont.ui(12, weight: .semibold))
                                .foregroundStyle(JazTheme.onPrimary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 40)
                                .background(Capsule().fill(JazTheme.primary))
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(pending)
                        if pending {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("Ask for changes", text: $clarification)
                            .font(JazFont.ui(12))
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.bg))
                        Button("Send") {
                            Task { await sendClarification(to: approvalID) }
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                        .frame(minWidth: 44, minHeight: 40)
                        .contentShape(Rectangle())
                        .disabled(clarification.trimmed.isEmpty || pending)
                    }
                    if let error {
                        Text(error)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            }
        }
        .padding(12)
        .jazPanelBackground()
    }

    private var planBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let explanation = displayedExplanation {
                MarkdownText(
                        text: explanation,
                        fontSize: 13,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                .transition(.opacity)
            }

            if !displayedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(displayedEntries) { entry in
                        PlanEntryRow(
                            entry: entry,
                            strikeCompleted: surface.strikeCompleted,
                            findHighlight: findHighlight
                        )
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var displayedExplanation: String? {
        let text = surface.explanation?.trimmed ?? ""
        guard !text.isEmpty else { return nil }
        guard shouldCollapseExplanation, !effectiveExpanded else { return text }
        return "\(String(text.prefix(collapsedPlanExplanationLimit)).trimmed)..."
    }

    private var displayedEntries: [PlanEntry] {
        guard shouldCollapseEntries, !effectiveExpanded else { return surface.entries }
        return Array(surface.entries.prefix(collapsedPlanEntryLimit))
    }

    private var shouldCollapse: Bool {
        shouldCollapseEntries || shouldCollapseExplanation
    }

    private var shouldCollapseEntries: Bool {
        surface.entries.count > collapsedPlanEntryLimit
    }

    private var shouldCollapseExplanation: Bool {
        (surface.explanation?.trimmed.count ?? 0) > collapsedPlanExplanationLimit
    }

    private var progressTotal: Int {
        surface.entries.filter { SessionEventLogic.planStepState($0) != nil }.count
    }

    private var progressDone: Int {
        surface.entries.filter { SessionEventLogic.planStepState($0) == .completed }.count
    }

    private func sendApproval(to sessionID: String) async {
        pending = true
        error = nil
        do {
            try await streams.sendFallback(
                sessionID: sessionID,
                text: "Implement the plan.",
                parentVisible: sessionID != currentSessionID
            )
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func sendClarification(to sessionID: String) async {
        let text = clarification.trimmed
        guard !text.isEmpty else { return }
        pending = true
        error = nil
        do {
            try await streams.sendFallback(
                sessionID: sessionID,
                text: text,
                planRequested: true,
                parentVisible: sessionID != currentSessionID
            )
            clarification = ""
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

private struct PlanEntryRow: View {
    var entry: PlanEntry
    var strikeCompleted: Bool
    var findHighlight: TextFindHighlight?

    private var state: PlanStepState? {
        SessionEventLogic.planStepState(entry)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            PlanIcon(state: state)
                .padding(.top, 1)
            Text(renderedContent)
                .strikethrough(strikeCompleted && state == .completed)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var renderedContent: AttributedString {
        var attributed = AttributedString(entry.content)
        attributed.font = JazFont.ui(13)
        attributed.foregroundColor = JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private struct PlanCollapseButton: View {
    var expanded: Bool
    var hiddenCount: Int
    var action: () -> Void

    private var label: String {
        if expanded {
            return "Collapse"
        }
        if hiddenCount > 0 {
            return "Show full details (+\(hiddenCount))"
        }
        return "Show full details"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                Text(label)
                    .font(JazFont.ui(12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(JazTheme.primary)
            .padding(.horizontal, 11)
            .frame(minHeight: 40)
            .background(Capsule().fill(JazTheme.bg))
            .overlay(
                Capsule()
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(expanded ? "Collapse details" : "Show full details")
    }
}

private struct PlanIcon: View {
    var state: PlanStepState?

    var body: some View {
        switch state {
        case .active:
            ProgressView()
                .controlSize(.small)
                .tint(JazTheme.running)
                .frame(width: 16, height: 16)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(JazTheme.ok)
                .frame(width: 16, height: 16)
        case .pending:
            Circle()
                .strokeBorder(JazTheme.ink3, lineWidth: 1)
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16)
        case nil:
            Circle()
                .fill(JazTheme.ink3)
                .frame(width: 4, height: 4)
                .frame(width: 16, height: 16)
        }
    }
}

struct PermissionCard: View {
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var event: SessionEvent
    var permission: ACPPermission
    var resolution: ACPPermission?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var findHighlight: TextFindHighlight?

    @State private var selectedOption = ""
    @State private var text = ""
    @State private var answers: [String: String] = [:]
    @State private var pending = false
    @State private var error: String?
    @State private var localAnswered = false
    @State private var questionIndex = 0
    @State private var questionDirection = 1
    @State private var expandedAfterSettlement = false

    private var status: String {
        SessionEventLogic.normalized(resolution?.status ?? permission.status)
    }

    private var selectedPermissionID: String {
        if !selectedOption.isEmpty { return selectedOption }
        if let id = resolution?.selectedOptionID, !id.isEmpty { return id }
        return permission.selectedOptionID ?? ""
    }

    private var selectedPermissionName: String? {
        let id = selectedPermissionID
        guard !id.isEmpty else { return nil }
        return permission.options?.first { $0.id == id }?.name ?? id
    }

    private var isCancelled: Bool {
        status == "cancelled"
    }

    private var isAnswered: Bool {
        localAnswered ||
            status == "selected" ||
            status == "approved" ||
            status == "rejected" ||
            !selectedPermissionID.isEmpty
    }

    private var isSettled: Bool {
        isAnswered || isCancelled
    }

    private var statusLabel: String {
        if isCancelled { return "Cancelled" }
        if let selectedPermissionName { return selectedPermissionName }
        if status == "approved" { return "Approved" }
        if status == "rejected" { return "Rejected" }
        return "Answered"
    }

    private var statusIcon: String {
        isCancelled ? "xmark.circle.fill" : "checkmark.circle.fill"
    }

    private var statusColor: Color {
        isCancelled ? JazTheme.danger : JazTheme.ok
    }

    private var permissionTitle: String {
        permission.title ?? (permission.questions?.isEmpty == false ? "Clarifying questions" : "Permission request")
    }

    private var collapsedQuestionSummary: String {
        let count = permission.questions?.count ?? 0
        return "Asked \(count) question\(count == 1 ? "" : "s")\(isCancelled ? " · cancelled" : "")"
    }

    private var revealForFind: Bool {
        containsFindQuery(permissionSearchText, highlight: findHighlight)
    }

    private var permissionSearchText: String {
        var parts = [permissionTitle, permission.status, resolution?.status, selectedPermissionName, selectedPermissionID]
            .compactMap { $0 }
        parts += (permission.options ?? []).flatMap { option in
            [option.name, option.kind].compactMap { $0 }
        }
        parts += (permission.locations ?? []).map { location in
            if let line = location.line {
                return "\(location.path):\(line)"
            }
            return location.path
        }
        parts += (permission.questions ?? []).flatMap { question in
            [question.header, question.question].compactMap { $0 } +
                (question.options ?? []).flatMap { option in
                    [option.label, option.description].compactMap { $0 }
                }
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        if let questions = permission.questions, !questions.isEmpty, isSettled, !expandedAfterSettlement, !revealForFind {
            Button {
                withAnimation(.easeOut(duration: reduceMotion ? 0.01 : 0.16)) {
                    expandedAfterSettlement = true
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                    Text(highlightedInlineText(
                        collapsedQuestionSummary,
                        font: JazFont.mono(12),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(1)
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)
                .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
        } else {
            permissionPanel
        }
    }

    private var permissionPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            permissionHeader

            if let questions = permission.questions, !questions.isEmpty {
                questionsView(questions)
            } else {
                optionsView
            }

            if let error {
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
            }
        }
        .padding(12)
        .jazPanelBackground()
    }

    private var permissionHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(highlightedInlineText(
                    permissionTitle,
                    font: JazFont.ui(13, weight: .semibold),
                    color: JazTheme.ink,
                    findHighlight: findHighlight
                ))
                    .lineLimit(2)

                if let locations = permission.locations, !locations.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(locations, id: \.self) { location in
                            PermissionLocationPill(
                                location: location,
                                onOpenFileReference: onOpenFileReference,
                                findHighlight: findHighlight
                            )
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            if isSettled {
                HStack(spacing: 4) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 11, weight: .medium))
                    Text(highlightedInlineText(
                        statusLabel,
                        font: JazFont.ui(11, weight: .medium),
                        color: statusColor,
                        findHighlight: findHighlight
                    ))
                }
                .foregroundStyle(statusColor)
                .lineLimit(1)
            } else if let questions = permission.questions, !questions.isEmpty {
                Text("\(safeQuestionIndex(for: questions) + 1) / \(questions.count)")
                    .font(JazFont.mono(11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func questionsView(_ questions: [ACPQuestion]) -> some View {
        let safeIndex = safeQuestionIndex(for: questions)
        let current = questions[safeIndex]
        let isFirst = safeIndex == 0
        let isLast = safeIndex == questions.count - 1

        VStack(alignment: .leading, spacing: 12) {
            questionBody(current, questions: questions, index: safeIndex)
                .id(current.id)
                .transition(
                    .opacity.combined(
                        with: .move(edge: questionDirection >= 0 ? .trailing : .leading)
                    )
                )
                .frame(minHeight: 124, alignment: .topLeading)

            HStack(spacing: 10) {
                Button {
                    goToQuestion(safeIndex - 1, total: questions.count)
                } label: {
                    Label("Back", systemImage: "arrow.left")
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 40)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isFirst)
                .opacity(isFirst ? 0 : 1)

                Spacer(minLength: 4)

                if questions.count > 1 {
                    QuestionDots(
                        questions: questions,
                        currentIndex: safeIndex,
                        answers: answers
                    ) { index in
                        goToQuestion(index, total: questions.count)
                    }
                }

                Spacer(minLength: 4)

                if !isLast {
                    Button {
                        goToQuestion(safeIndex + 1, total: questions.count)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Next")
                            Image(systemName: "arrow.right")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.bg))
                        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(isSettled || pending)
                } else {
                    Button {
                        Task { await submitQuestions(questions) }
                    } label: {
                        HStack(spacing: 6) {
                            if pending {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(JazTheme.onPrimary)
                            } else {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(pending ? "Submitting" : "Submit")
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 13)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(questionsComplete(questions) ? JazTheme.primary : JazTheme.surface3))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(!questionsComplete(questions) || isSettled || pending)
                    .opacity(isSettled ? 0 : 1)
                }
            }
        }
        .animation(.easeOut(duration: reduceMotion ? 0.01 : 0.16), value: questionIndex)
    }

    private func questionBody(_ question: ACPQuestion, questions: [ACPQuestion], index: Int) -> some View {
        let options = question.options ?? []
        let selected = answers[question.id] ?? ""
        let showOther = question.isOther == true || options.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            if let header = question.header, !header.trimmed.isEmpty {
                Text(highlightedInlineText(
                    header,
                    font: JazFont.ui(11, weight: .medium),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
                    .textCase(.uppercase)
            }

            Text(highlightedInlineText(
                question.question,
                font: JazFont.ui(15, weight: .medium),
                color: JazTheme.ink,
                findHighlight: findHighlight
            ))
                .fixedSize(horizontal: false, vertical: true)

            if !options.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.label) { option in
                        QuestionOptionRow(
                            option: option,
                            selected: selected == option.label,
                            disabled: isSettled || pending,
                            findHighlight: findHighlight
                        ) {
                            pickQuestionOption(option.label, questions: questions, index: index)
                        }
                    }
                }
                .padding(.top, 4)
            }

            if showOther {
                answerField(
                    question: question,
                    options: options,
                    isLast: index == questions.count - 1,
                    total: questions.count,
                    index: index
                )
                .padding(.top, options.isEmpty ? 4 : 0)
            }
        }
    }

    private var optionsView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let options = permission.options, !options.isEmpty {
                FlowLayout(spacing: 7) {
                    ForEach(options) { option in
                        PermissionOptionChip(
                            option: option,
                            selected: selectedPermissionID == option.id,
                            pending: pending && selectedOption == option.id,
                            disabled: isSettled || pending,
                            findHighlight: findHighlight
                        ) {
                            Task { await choose(option.id) }
                        }
                    }
                }
            }

            if !isSettled {
                HStack(alignment: .center, spacing: 8) {
                    TextField("Reply with details", text: $text, axis: .vertical)
                        .font(JazFont.ui(12))
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                .fill(JazTheme.bg)
                        )
                        .frame(minHeight: 40)
                        .disabled(pending)

                    Button {
                        Task { await sendText() }
                    } label: {
                        Label("Reply", systemImage: "checkmark")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(text.trimmed.isEmpty || pending ? JazTheme.ink3 : JazTheme.ink)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.bg))
                            .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(text.trimmed.isEmpty || pending)
                }
            }
        }
    }

    private func questionsComplete(_ questions: [ACPQuestion]) -> Bool {
        questions.allSatisfy { answers[$0.id]?.trimmed.isEmpty == false }
    }

    private func safeQuestionIndex(for questions: [ACPQuestion]) -> Int {
        min(max(questionIndex, 0), max(questions.count - 1, 0))
    }

    private func goToQuestion(_ index: Int, total: Int) {
        guard total > 0 else { return }
        let next = min(max(index, 0), total - 1)
        guard next != questionIndex else { return }
        questionDirection = next > questionIndex ? 1 : -1
        withAnimation(.easeOut(duration: reduceMotion ? 0.01 : 0.16)) {
            questionIndex = next
        }
    }

    private func pickQuestionOption(_ label: String, questions: [ACPQuestion], index: Int) {
        guard !isSettled, !pending, questions.indices.contains(index) else { return }
        answers[questions[index].id] = label
        guard index < questions.count - 1 else { return }
        let delay = reduceMotion ? 0 : 0.14
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard questionIndex == index else { return }
            goToQuestion(index + 1, total: questions.count)
        }
    }

    @ViewBuilder
    private func answerField(question: ACPQuestion, options: [ACPQuestionOption], isLast: Bool, total: Int, index: Int) -> some View {
        let placeholder = options.isEmpty ? "Type your answer" : "Other answer"
        let binding = Binding<String>(
            get: {
                let selected = answers[question.id] ?? ""
                if options.isEmpty || !options.contains(where: { $0.label == selected }) {
                    return selected
                }
                return ""
            },
            set: { value in answers[question.id] = value }
        )

        Group {
            if question.isSecret == true {
                SecureField(placeholder, text: binding)
            } else {
                TextField(placeholder, text: binding)
            }
        }
        .font(JazFont.ui(12))
        .textFieldStyle(.plain)
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .disabled(isSettled || pending)
        .onSubmit {
            if isLast {
                let questions = permission.questions ?? []
                if questionsComplete(questions) {
                    Task { await submitQuestions(questions) }
                }
            } else {
                goToQuestion(index + 1, total: total)
            }
        }
    }

    private func choose(_ optionID: String) async {
        guard !isSettled, !pending else { return }
        pending = true
        selectedOption = optionID
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: optionID,
                    text: nil,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: nil
                )
            )
        } catch {
            selectedOption = ""
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func sendText() async {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, !isSettled, !pending else { return }
        pending = true
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: nil,
                    text: trimmed,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: nil
                )
            )
            localAnswered = true
            text = ""
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func submitQuestions(_ questions: [ACPQuestion]) async {
        guard !questions.isEmpty, questionsComplete(questions), !isSettled, !pending else { return }
        pending = true
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: nil,
                    text: nil,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: Dictionary(
                        uniqueKeysWithValues: questions.map {
                            ($0.id, InteractiveAnswerValue(answers: [answers[$0.id]?.trimmed ?? ""]))
                        }
                    )
                )
            )
            localAnswered = true
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

private struct PermissionLocationPill: View {
    var location: ACPPermissionLocation
    var onOpenFileReference: (FileReference) -> Void
    var findHighlight: TextFindHighlight?

    private var label: String {
        if let line = location.line {
            return "\(location.path):\(line)"
        }
        return location.path
    }

    private var reference: FileReference? {
        let path = location.path.trimmed
        guard !path.isEmpty else { return nil }
        return FileReference(path: path, line: location.line)
    }

    @ViewBuilder
    var body: some View {
        if let reference {
            Button {
                onOpenFileReference(reference)
            } label: {
                pillLabel(foreground: JazTheme.primaryStrong, fill: JazTheme.bg)
            }
            .buttonStyle(PressableButtonStyle())
            .frame(minHeight: 40)
            .contentShape(Rectangle())
            .accessibilityLabel("Open \(label)")
        } else {
            pillLabel(foreground: JazTheme.ink3, fill: JazTheme.bg)
        }
    }

    private func pillLabel(foreground: Color, fill: Color) -> some View {
        Text(highlightedInlineText(
            label,
            font: JazFont.mono(11),
            color: foreground,
            findHighlight: findHighlight
        ))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 0.5))
    }
}

private struct PermissionOptionChip: View {
    var option: ACPPermissionOption
    var selected: Bool
    var pending: Bool
    var disabled: Bool
    var findHighlight: TextFindHighlight?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if pending {
                    ProgressView()
                        .controlSize(.small)
                        .tint(selected ? JazTheme.primaryStrong : JazTheme.ink2)
                } else {
                    Image(systemName: selected ? "checkmark.circle.fill" : iconName)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(highlightedInlineText(
                    option.name,
                    font: JazFont.ui(12, weight: .semibold),
                    color: selected ? JazTheme.primaryStrong : JazTheme.ink,
                    findHighlight: findHighlight
                ))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? JazTheme.primaryStrong : JazTheme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Capsule().fill(selected ? JazTheme.primarySoft : JazTheme.bg))
            .overlay(Capsule().strokeBorder(selected ? JazTheme.primary : JazTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled && !selected ? 0.6 : 1)
    }

    private var iconName: String {
        let normalized = SessionEventLogic.normalized(option.kind ?? option.name)
        if normalized.contains("reject") || normalized.contains("deny") || normalized.contains("cancel") {
            return "xmark"
        }
        return "checkmark"
    }
}

private struct QuestionOptionRow: View {
    var option: ACPQuestionOption
    var selected: Bool
    var disabled: Bool
    var findHighlight: TextFindHighlight?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? JazTheme.primary : JazTheme.ink3)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedInlineText(
                        option.label,
                        font: JazFont.ui(12, weight: .semibold),
                        color: selected ? JazTheme.primaryStrong : JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                        .fixedSize(horizontal: false, vertical: true)

                    if let description = option.description, !description.trimmed.isEmpty {
                        Text(highlightedInlineText(
                            description,
                            font: JazFont.ui(11),
                            color: JazTheme.ink3,
                            findHighlight: findHighlight
                        ))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(selected ? JazTheme.primarySoft : JazTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .strokeBorder(selected ? JazTheme.primary : JazTheme.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled && !selected ? 0.6 : 1)
    }
}

private struct QuestionDots: View {
    var questions: [ACPQuestion]
    var currentIndex: Int
    var answers: [String: String]
    var onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                let current = index == currentIndex
                let answered = answers[question.id]?.trimmed.isEmpty == false
                Button {
                    onSelect(index)
                } label: {
                    Capsule()
                        .fill(current ? JazTheme.primary : (answered ? JazTheme.ink3 : JazTheme.border))
                        .frame(width: current ? 20 : 6, height: 6)
                        .frame(minWidth: 24, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Question \(index + 1)")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

struct ArtifactCard: View {
    var artifact: ArtifactEvent
    var pending = false
    var executionError: String?
    var onOpenURL: (URL) -> Void = { _ in }
    var onSendPrompt: (String) -> Void = { _ in }
    var findHighlight: TextFindHighlight?
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: artifactIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(JazTheme.primarySoft))

                VStack(alignment: .leading, spacing: 3) {
                    Text(highlightedInlineText(
                        artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title,
                        font: JazFont.ui(13, weight: .semibold),
                        color: JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(2)
                    Text(highlightedInlineText(
                        metadata,
                        font: JazFont.mono(11),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                }
                Spacer(minLength: 8)
            }

            if let sourceFindSnippet {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                        .padding(.top, 2)
                    Text(highlightedInlineText(
                        sourceFindSnippet,
                        font: JazFont.mono(11),
                        color: JazTheme.ink2,
                        findHighlight: findHighlight
                    ))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
                )
            }

            if let executionError, !executionError.trimmed.isEmpty {
                ArtifactErrorBanner(message: executionError, findHighlight: findHighlight)
            } else if pending {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(JazTheme.running)
                    Text(highlightedInlineText(
                        artifact.loadingMessages?.first ?? "Rendering",
                        font: JazFont.mono(11),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
            } else if ArtifactDocumentBuilder.isRenderable(artifact) {
                ArtifactInlinePreview(
                    artifact: artifact,
                    onOpenURL: onOpenURL,
                    onSendPrompt: onSendPrompt
                )
            }

            HStack(spacing: 8) {
                Button {
                    showPreview = true
                } label: {
                    Label(previewLabel, systemImage: previewIcon)
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(pending)
                .opacity(pending ? 0.55 : 1)

                if !ArtifactDocumentBuilder.isRenderable(artifact) {
                    Text(highlightedInlineText(
                        "Source only",
                        font: JazFont.mono(11),
                        color: JazTheme.warning,
                        findHighlight: findHighlight
                    ))
                }
            }
        }
        .padding(12)
        .jazPanelBackground()
        .sheet(isPresented: $showPreview) {
            ArtifactPreviewSheet(
                artifact: artifact,
                initialTab: shouldOpenSource ? .source : .preview,
                onOpenURL: onOpenURL,
                onSendPrompt: onSendPrompt,
                findHighlight: findHighlight
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    private var artifactIcon: String {
        artifact.artifactType == "html" ? "safari" : "sparkles.rectangle.stack"
    }

    private var metadata: String {
        let parts = [
            artifact.artifactType?.trimmed.isEmpty == false ? artifact.artifactType : nil,
            artifact.bytes.map(formatSize)
        ].compactMap { $0 }
        return parts.isEmpty ? "interactive artifact" : parts.joined(separator: " · ")
    }

    private var shouldOpenSource: Bool {
        executionError?.trimmed.isEmpty == false || !ArtifactDocumentBuilder.isRenderable(artifact)
    }

    private var sourceFindSnippet: String? {
        guard let query = findHighlight?.normalizedQuery, !query.isEmpty else { return nil }
        return findSnippet(in: artifact.widgetCode, query: query, context: 72)
    }

    private var previewLabel: String {
        shouldOpenSource ? "Source" : "Preview"
    }

    private var previewIcon: String {
        shouldOpenSource ? "doc.text" : "rectangle.on.rectangle"
    }
}

private enum ArtifactPreviewTab: String, CaseIterable, Identifiable {
    case preview
    case source

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preview: "Preview"
        case .source: "Source"
        }
    }
}

private struct ArtifactPreviewSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastStore.self) private var toastStore

    var artifact: ArtifactEvent
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void
    var findHighlight: TextFindHighlight?

    @State private var tab: ArtifactPreviewTab
    @State private var error: String?

    init(
        artifact: ArtifactEvent,
        initialTab: ArtifactPreviewTab = .preview,
        onOpenURL: @escaping (URL) -> Void = { _ in },
        onSendPrompt: @escaping (String) -> Void = { _ in },
        findHighlight: TextFindHighlight? = nil
    ) {
        self.artifact = artifact
        self.onOpenURL = onOpenURL
        self.onSendPrompt = onSendPrompt
        self.findHighlight = findHighlight
        self._tab = State(initialValue: initialTab)
    }

    private var renderable: Bool {
        ArtifactDocumentBuilder.isRenderable(artifact)
    }

    private var document: String {
        ArtifactDocumentBuilder.document(for: artifact, colorScheme: colorScheme)
    }

    private var sourceText: String {
        artifact.widgetCode.trimmed.isEmpty ? "No artifact source." : artifact.widgetCode
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Artifact view", selection: $tab) {
                    ForEach(ArtifactPreviewTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(JazTheme.border)

                if let error, tab == .preview {
                    ArtifactErrorBanner(message: error, findHighlight: findHighlight)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }

                Group {
                    if tab == .preview, renderable {
                        ArtifactWebView(
                            document: document,
                            error: $error,
                            onOpenURL: onOpenURL,
                            onSendPrompt: { text in
                                onSendPrompt(text)
                                dismiss()
                            }
                        )
                    } else {
                        ArtifactSourceView(source: artifact.widgetCode, findHighlight: findHighlight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(JazTheme.bg)
            .navigationTitle(artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            UIPasteboard.general.string = sourceText
                            toastStore.show("Copied artifact source", style: .success)
                        } label: {
                            Label("Copy source", systemImage: "doc.on.doc")
                        }

                        ShareLink(item: sourceText) {
                            Label("Share source", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(JazTheme.ink2)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Artifact actions")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .semibold))
                        .frame(minHeight: 40)
                }
            }
            .onChange(of: renderable) { _, next in
                if !next { tab = .source }
            }
            .onAppear {
                if !renderable { tab = .source }
            }
        }
    }
}

private struct ArtifactInlinePreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var artifact: ArtifactEvent
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void

    @State private var height: CGFloat = artifactSheetInitialHeight
    @State private var error: String?

    private var document: String {
        ArtifactDocumentBuilder.document(for: artifact, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            ArtifactWebView(
                document: document,
                error: $error,
                scrollEnabled: false,
                contentInset: 0,
                onOpenURL: onOpenURL,
                onSendPrompt: onSendPrompt,
                onHeightChange: { nextHeight in
                    let clamped = clampArtifactHeight(nextHeight, maxHeight: artifactInlineMaxHeight)
                    if abs(height - clamped) > 1 {
                        withAnimation(.easeOut(duration: 0.16)) {
                            height = clamped
                        }
                    }
                }
            )
            .frame(height: height)

            if let error {
                Divider().overlay(JazTheme.border)
                ArtifactErrorBanner(message: error)
                    .padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.bg)
        )
    }
}

private struct ArtifactWebView: UIViewRepresentable {
    var document: String
    @Binding var error: String?
    var scrollEnabled = true
    var contentInset: CGFloat = 14
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            error: $error,
            onOpenURL: onOpenURL,
            onSendPrompt: onSendPrompt,
            onHeightChange: onHeightChange
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "jazArtifact")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: URL(string: "https://artifact.local/"))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        context.coordinator.onSendPrompt = onSendPrompt
        context.coordinator.onHeightChange = onHeightChange
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        if context.coordinator.loadedDocument != document {
            context.coordinator.loadedDocument = document
            error = nil
            webView.loadHTMLString(document, baseURL: URL(string: "https://artifact.local/"))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazArtifact")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        @Binding var error: String?
        var onOpenURL: (URL) -> Void
        var onSendPrompt: (String) -> Void
        var onHeightChange: (CGFloat) -> Void
        var loadedDocument = ""

        init(
            error: Binding<String?>,
            onOpenURL: @escaping (URL) -> Void,
            onSendPrompt: @escaping (String) -> Void,
            onHeightChange: @escaping (CGFloat) -> Void
        ) {
            self._error = error
            self.onOpenURL = onOpenURL
            self.onSendPrompt = onSendPrompt
            self.onHeightChange = onHeightChange
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "jaz:artifact-height":
                if let height = body["height"] as? CGFloat {
                    onHeightChange(height)
                } else if let height = body["height"] as? Double {
                    onHeightChange(CGFloat(height))
                } else if let height = body["height"] as? Int {
                    onHeightChange(CGFloat(height))
                }
            case "jaz:artifact-error":
                error = body["message"] as? String ?? "Artifact error"
            case "jaz:artifact-link":
                guard let href = body["href"] as? String,
                      let url = URL(string: href)
                else { return }
                onOpenURL(url)
            case "jaz:artifact-send-prompt":
                let text = (body["text"] as? String)?.trimmed ?? ""
                guard !text.isEmpty else { return }
                onSendPrompt(text)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }
    }
}

private func clampArtifactHeight(_ height: CGFloat, maxHeight: CGFloat) -> CGFloat {
    guard height.isFinite else { return artifactPreviewMinHeight }
    return min(maxHeight, max(artifactPreviewMinHeight, height.rounded(.up)))
}

private struct ArtifactSourceView: View {
    var source: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(renderedSource)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JazTheme.bg)
    }

    private var renderedSource: AttributedString {
        let text = source.trimmed.isEmpty ? "No artifact source." : source
        var attributed = AttributedString(text)
        attributed.font = JazFont.mono(12)
        attributed.foregroundColor = source.trimmed.isEmpty ? JazTheme.ink3 : JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private struct ArtifactErrorBanner: View {
    var message: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(JazTheme.danger)
                .padding(.top, 1)
            Text(highlightedInlineText(
                message,
                font: JazFont.mono(11),
                color: JazTheme.danger,
                findHighlight: findHighlight
            ))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.dangerSoft)
        )
    }
}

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
                    MarkdownText(
                        text: live.assistant,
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
    var offset = 0
    return tools.map { tool in
        let item = LiveToolFindItem(
            tool: tool,
            findHighlight: findHighlight?.offset(by: offset)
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

struct ChatComposer: View {
    @Environment(AppPreferences.self) private var preferences
    @Environment(WorkspaceFileStore.self) private var workspaceFiles
    @Environment(SkillCatalogStore.self) private var skillCatalog
    var sessionID: String
    var fileRoot: String?
    var running: Bool
    var stopping: Bool = false
    var planAvailable: Bool = true
    var onSend: (String, Bool, [AttachmentUpload]) -> Void
    var onVoice: (() -> Void)? = nil
    var onCancel: () -> Void

    @State private var text = ""
    @State private var planRequested = false
    @State private var attachments: [AttachmentUpload] = []
    @State private var importingFiles = false
    @State private var dropTargeted = false
    @State private var importError: String?
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var dismissedMentionStart: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            DraftAttachmentChips(attachments: attachments, onRemove: removeAttachment)
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            mentionSuggestions

            composerCard
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .jazAttachmentDropTarget(dropTargeted)
        .onDrop(
            of: AttachmentUploadLoader.droppedFileTypeIdentifiers,
            isTargeted: $dropTargeted,
            perform: handleDrop
        )
        .fileImporter(
            isPresented: $importingFiles,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .alert("Could not attach file", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .onAppear {
            restoreDraft()
        }
        .onChange(of: sessionID) { _, _ in
            restoreDraft()
        }
        .onChange(of: planAvailable) { _, available in
            if !available {
                planRequested = false
            }
        }
        .task(id: normalizedFileRoot) {
            guard let normalizedFileRoot else { return }
            await workspaceFiles.load(root: normalizedFileRoot)
        }
        .task {
            await skillCatalog.load()
        }
    }

    @ViewBuilder
    private var mentionSuggestions: some View {
        if let trigger = activeMentionTrigger {
            MentionSuggestionPanel(
                title: trigger.sigil == "$" ? "Skills" : "Files",
                systemImage: trigger.sigil == "$" ? "sparkles" : "at",
                loading: trigger.sigil == "$" ? skillCatalog.isLoading : fileMentionLoading,
                error: trigger.sigil == "$" ? skillCatalog.error : fileMentionError,
                truncated: trigger.sigil == "@" && currentFileIndex?.truncated == true,
                emptyText: trigger.sigil == "$" ? "No matching skills" : "No matching files",
                suggestions: mentionSuggestionItems,
                onSelect: insertMention,
                onDismiss: {
                    dismissedMentionStart = activeMentionTrigger?.startOffset
                }
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if planRequested {
                HStack(spacing: 3) {
                    Image(systemName: "list.bullet.clipboard")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Plan")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(JazTheme.onPrimary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(JazTheme.primary))
                .transition(.scale.combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button {
                        importingFiles = true
                    } label: {
                        Label("Attach file", systemImage: "paperclip")
                    }
                    if planAvailable {
                        Toggle(isOn: $planRequested) {
                            Label("Plan mode", systemImage: "list.bullet.clipboard")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(JazTheme.surface3))
                        .contentShape(Circle())
                }
                .menuStyle(.button)
                .accessibilityLabel("Composer options")

                TextField(
                    running ? "Queue a message…" : "Reply to jaz",
                    text: $text,
                    axis: .vertical
                )
                .font(.system(size: 16))
                .foregroundStyle(JazTheme.ink)
                // Prose composer: keep native iOS text behaviour (autocorrect,
                // predictive/inline suggestions, smart punctuation, sentence
                // capitalisation). Identifier fields like search/URL still opt out.
                .textInputAutocapitalization(.sentences)
                .focused($focused)
                .lineLimit(1...6)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .onChange(of: text) { _, value in
                    pruneMentionTokens(for: value)
                    if MentionCodec.activeTrigger(atEndOf: value)?.startOffset != dismissedMentionStart {
                        dismissedMentionStart = nil
                    }
                    persistDraft()
                }

                if let onVoice {
                    Button(action: onVoice) {
                        Image(systemName: "waveform")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(running ? JazTheme.ink3 : JazTheme.ink2)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(running)
                    .accessibilityLabel("Voice mode")
                }

                if showStopButton {
                    Button(action: onCancel) {
                        Image(systemName: stopping ? "ellipsis" : "square.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(JazTheme.onPrimary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(JazTheme.primary))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(stopping)
                    .accessibilityLabel(stopping ? "Stopping" : "Stop")
                } else {
                    Button(action: submitComposer) {
                        Image(systemName: running ? "text.badge.plus" : "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(sendDisabled ? JazTheme.ink3 : JazTheme.onPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(sendDisabled ? JazTheme.surface2 : JazTheme.primary)
                            )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(sendDisabled)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(running ? "Queue message" : "Send message")
                }
            }
            .animation(.easeOut(duration: 0.16), value: planRequested)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(JazTheme.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
    }

    private var normalizedFileRoot: String? {
        let root = fileRoot?.trimmed ?? ""
        return root.isEmpty ? nil : root
    }

    private var showStopButton: Bool {
        running && text.trimmed.isEmpty
    }

    private var sendDisabled: Bool {
        text.trimmed.isEmpty
    }

    private var currentFileIndex: WorkspaceFileIndex? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.indexes[normalizedFileRoot]
    }

    private var activeMentionTrigger: ActiveMentionTrigger? {
        guard focused else { return nil }
        let allowedSigils: Set<Character> = normalizedFileRoot == nil ? ["$"] : ["@", "$"]
        guard let trigger = MentionCodec.activeTrigger(atEndOf: text, allowedSigils: allowedSigils) else { return nil }
        if trigger.startOffset == dismissedMentionStart { return nil }
        return trigger
    }

    private var fileMentionLoading: Bool {
        guard let normalizedFileRoot else { return false }
        return workspaceFiles.loadingRoots.contains(normalizedFileRoot)
    }

    private var fileMentionError: String? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.errors[normalizedFileRoot]
    }

    private var mentionSuggestionItems: [ComposerMentionSuggestion] {
        guard let trigger = activeMentionTrigger else { return [] }
        switch trigger.sigil {
        case "$":
            return skillSuggestions(for: trigger)
        case "@":
            return fileSuggestions(for: trigger)
        default:
            return []
        }
    }

    private func skillSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        skillCatalog.skills.compactMap { skill -> ComposerMentionSuggestion? in
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: skill.name) else { return nil }
            let token = InlineMentionToken(
                display: "$\(skill.name)",
                expansion: MentionCodec.encode(sigil: "$", name: skill.name, target: skill.path)
            )
            return ComposerMentionSuggestion(
                kind: .skill,
                label: skill.name,
                detail: skill.description,
                badge: nil,
                match: match,
                token: token
            )
        }
        .sorted { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
        .prefix(20)
        .map { $0 }
    }

    private func fileSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        guard let index = currentFileIndex, !index.root.isEmpty else { return [] }
        return index.entries.compactMap { entry -> ComposerMentionSuggestion? in
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: entry.path) else { return nil }
            let target = index.root.hasSuffix("/") ? "\(index.root)\(entry.path)" : "\(index.root)/\(entry.path)"
            let token = InlineMentionToken(
                display: "@\(entry.path)",
                expansion: MentionCodec.encode(sigil: "@", name: entry.path, target: target)
            )
            return ComposerMentionSuggestion(
                kind: entry.dir ? .directory : .file,
                label: entry.path,
                detail: nil,
                badge: entry.dir ? "dir" : nil,
                match: match,
                token: token
            )
        }
        .sorted { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            if lhs.kind != rhs.kind {
                return lhs.kind == .directory
            }
            let lhsDepth = lhs.label.filter { $0 == "/" }.count
            let rhsDepth = rhs.label.filter { $0 == "/" }.count
            if lhsDepth != rhsDepth {
                return lhsDepth < rhsDepth
            }
            if lhs.label.count != rhs.label.count {
                return lhs.label.count < rhs.label.count
            }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
        .prefix(20)
        .map { $0 }
    }

    private func insertMention(_ suggestion: ComposerMentionSuggestion) {
        guard let trigger = activeMentionTrigger else { return }
        let next = MentionCodec.insert(suggestion.token, into: text, replacing: trigger)
        text = next
        mentionTokens[suggestion.token.display] = suggestion.token
        dismissedMentionStart = nil
        persistDraft()
        focused = true
    }

    private func pruneMentionTokens(for value: String) {
        mentionTokens = mentionTokens.filter { display, _ in
            value.contains(display)
        }
    }

    private var visibleMentionTokens: [InlineMentionToken] {
        mentionTokens.values.sorted { lhs, rhs in
            lhs.display.localizedStandardCompare(rhs.display) == .orderedAscending
        }
    }

    private func removeMention(_ token: InlineMentionToken) {
        text = MentionCodec.remove(token, from: text)
        mentionTokens[token.display] = nil
        persistDraft()
        focused = true
    }

    private func removeAttachment(_ id: AttachmentUpload.ID) {
        attachments.removeAll { $0.id == id }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            let loaded = try urls.map(loadAttachment)
            attachments.append(contentsOf: loaded)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { AttachmentUploadLoader.canLoadDroppedFile(from: $0) }
        guard !fileProviders.isEmpty else { return false }
        Task {
            do {
                let loaded = try await AttachmentUploadLoader.loadDroppedFiles(from: fileProviders)
                attachments.append(contentsOf: loaded)
            } catch {
                importError = error.localizedDescription
            }
        }
        return true
    }

    private func loadAttachment(from url: URL) throws -> AttachmentUpload {
        try AttachmentUploadLoader.load(from: url)
    }

    private func submitComposer() {
        guard !sendDisabled else { return }
        let outgoing = MentionCodec.expandMentions(
            in: text.trimmed,
            insertedTokens: mentionTokens,
            fileIndex: currentFileIndex,
            skills: skillCatalog.skills
        )
        guard !outgoing.isEmpty else { return }
        let outgoingAttachments = attachments
        onSend(outgoing, planAvailable && planRequested, outgoingAttachments)
        text = ""
        attachments = []
        mentionTokens = [:]
        planRequested = false
        preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: sessionID)
    }

    private func restoreDraft() {
        let draft = preferences.composerDraft(for: sessionID)
        mentionTokens = draft.tokens
        text = draft.text
    }

    private func persistDraft() {
        preferences.setDraft(
            ComposerDraft(text: text, tokens: mentionTokens),
            for: sessionID
        )
    }
}

enum ComposerMentionKind: Hashable {
    case skill
    case file
    case directory
}

struct ComposerMentionSuggestion: Identifiable, Hashable {
    var kind: ComposerMentionKind
    var label: String
    var detail: String?
    var badge: String?
    var match: FuzzyMatch
    var token: InlineMentionToken

    var id: String { token.display }
}

struct MentionSuggestionPanel: View {
    var title: String
    var systemImage: String
    var loading: Bool
    var error: String?
    var truncated: Bool
    var emptyText: String
    var suggestions: [ComposerMentionSuggestion]
    var onSelect: (ComposerMentionSuggestion) -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if truncated {
                    Text("limited")
                        .font(JazFont.ui(10, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(JazTheme.bg))
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(title.lowercased()) suggestions")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider().overlay(JazTheme.border)

            if loading && suggestions.isEmpty {
                SkeletonRows(count: 3)
                    .padding(10)
            } else if let error, suggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(JazTheme.danger)
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(2)
                }
                .padding(10)
            } else if suggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(JazTheme.ink3)
                    Text(emptyText)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
                .padding(10)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(suggestions) { suggestion in
                            Button {
                                onSelect(suggestion)
                            } label: {
                                MentionSuggestionRow(suggestion: suggestion)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 178)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
    }
}

private struct MentionSuggestionRow: View {
    var suggestion: ComposerMentionSuggestion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.label)
                    .font(suggestion.kind == .skill ? JazFont.ui(12, weight: .medium) : JazFont.mono(12))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = suggestion.detail, !detail.isEmpty {
                    Text(detail)
                        .font(JazFont.ui(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let badge = suggestion.badge {
                Text(badge)
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(JazTheme.bg))
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: suggestion.detail?.isEmpty == false ? 42 : 32)
        .contentShape(Rectangle())
    }

    private var icon: String {
        switch suggestion.kind {
        case .skill: "sparkles"
        case .directory: "folder"
        case .file: "doc.text"
        }
    }

    private var iconColor: Color {
        switch suggestion.kind {
        case .directory: JazTheme.accent
        case .skill, .file: JazTheme.primary
        }
    }
}

struct DraftAttachmentChips: View {
    var attachments: [AttachmentUpload]
    var onRemove: (AttachmentUpload.ID) -> Void

    var body: some View {
        if !attachments.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(attachments) { attachment in
                    HStack(spacing: 5) {
                        Image(systemName: "doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(JazTheme.primary)
                        Text(attachment.name)
                            .font(JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                        Text(formatSize(attachment.size))
                            .font(JazFont.ui(10))
                            .foregroundStyle(JazTheme.ink3)
                        Button {
                            onRemove(attachment.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(JazTheme.surface2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(attachment.name)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(JazTheme.surface))
                    .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MentionTokenChips: View {
    var tokens: [InlineMentionToken]
    var onRemove: (InlineMentionToken) -> Void

    var body: some View {
        if !tokens.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(tokens, id: \.display) { token in
                    HStack(spacing: 6) {
                        Image(systemName: systemImage(for: token))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(width: 14)
                        Text(token.display)
                            .font(token.display.first == "@" ? JazFont.mono(11, weight: .medium) : JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            onRemove(token)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(JazTheme.surface2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(token.display)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 3)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(JazTheme.primarySoft))
                    .overlay(Capsule().strokeBorder(JazTheme.primary.opacity(0.24), lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func systemImage(for token: InlineMentionToken) -> String {
        token.display.first == "$" ? "sparkles" : "at"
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

private func formatSize(_ size: Int) -> String {
    if size < 1024 { return "\(size) B" }
    if size < 1024 * 1024 { return "\(size / 1024) KB" }
    let mb = Double(size) / Double(1024 * 1024)
    return String(format: "%.1f MB", mb)
}
