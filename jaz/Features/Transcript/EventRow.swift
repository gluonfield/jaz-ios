// Event-stream rendering: the timeline EventRow and its child-agent header,
// run links, tool-run summaries and grouped tool disclosure.
// Extracted from the former TranscriptComponents grab-bag.

import SwiftUI

struct EventRow: View {
    var item: TimelineItem
    var timeline: TimelineBuild
    var currentSessionID: String
    /// The running turn's trailing row, which desktop draws live
    /// (`activityActive`): its thought reads "Thinking", its tools spin.
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }
    var errorAction: ErrorNoticeAction? = nil

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?

    var body: some View {
        let search = findHighlight.map { _ in
            TranscriptFindContent(item: item, timeline: timeline, sessionID: currentSessionID)
        }
        let highlights = search?.highlights(findHighlight)
        VStack(alignment: .leading, spacing: 8) {
            row(reasoningHighlight: highlights?.reasoning, bodyHighlight: highlights?.body)
            if let search {
                TranscriptFindDetails(passages: search.details, highlight: highlights?.details)
            }
        }
    }

    @ViewBuilder
    private func row(reasoningHighlight: TextFindHighlight?, bodyHighlight: TextFindHighlight?) -> some View {
        switch item {
        case let .event(event, _):
            if showsChildHeader {
                ChildAgentHeader(event: event, findHighlight: nil)
            }
            eventView(event, reasoningHighlight: reasoningHighlight, bodyHighlight: bodyHighlight)
        case let .tools(calls, _, _):
            ToolRunSummary(calls: calls, active: active, findHighlight: nil, onOpenWebURL: onOpenWebURL)
        case let .app(app, _, _):
            AppDeliverableCard(deliverable: app, findHighlight: nil)
        case let .compaction(compaction, _, _):
            ContextCompactionDivider(compaction: compaction, active: active)
        case .message:
            EmptyView()
        }
    }

    private var showsChildHeader: Bool {
        timeline.eventHeaderIDs.contains(item.id)
    }

    @ViewBuilder
    private func eventView(
        _ event: SessionEvent,
        reasoningHighlight: TextFindHighlight?,
        bodyHighlight: TextFindHighlight?
    ) -> some View {
        if let permission = event.permission, event.type == "permission_request",
           !SessionEventLogic.isPlanApprovalPermission(permission) {
            // Plan-approval permissions fall through to the plan surface below so
            // they render as the plan card, not a generic allow/reject prompt.
            PermissionCard(
                event: event,
                permission: permission,
                resolution: timeline.permissionResolutions[permission.id],
                onOpenFileReference: onOpenFileReference,
                findHighlight: nil
            )
        } else if let surface = SessionEventLogic.planSurface(from: event) {
            PlanCard(
                surface: surface,
                currentSessionID: currentSessionID,
                showsApprovalControls: false,
                findHighlight: nil,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if event.type == "artifact", let surface = event.presentation?.surface {
            PresentedSurfaceView(
                surface: surface,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL,
                onArtifactPrompt: onArtifactPrompt,
                findHighlight: nil
            )
        } else if event.type == "acp_thought", let thought = event.acp?.thought {
            // An event's ACP state is the job's state when it was recorded, so
            // every thought of a running turn reads "running". As on desktop,
            // only the running turn's trailing thought is still under way.
            ThinkingDisclosure(
                text: thought,
                pending: active,
                findHighlight: reasoningHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        } else if event.type == "acp_image", let images = event.acp?.images, !images.isEmpty {
            ProjectedImagesView(
                images: images,
                sessionID: currentSessionID,
                alignment: .leading
            )
        } else if event.type == "acp_message", let content = event.content {
            let address = assistantAddress(event)
            text(content, highlight: bodyHighlight)
                .messageInteractions(MessageInteractionTarget(address: address, role: .assistant, text: content))
        } else if let acp = event.acp,
                  acp.toolCalls?.isEmpty == false,
                  !SessionEventLogic.isParentChildACPEvent(event, pageSessionID: currentSessionID) {
            ToolRunSummary(
                calls: acp.toolCalls ?? [],
                active: active,
                findHighlight: nil,
                onOpenWebURL: onOpenWebURL
            )
        } else if let acp = event.acp, acp.error?.isEmpty == false {
            ErrorNotice(message: acp.error ?? "Agent failed.", findHighlight: nil, action: errorAction)
        } else if let content = event.content, !content.trimmed.isEmpty {
            text(content, highlight: bodyHighlight)
        } else if let assistant = event.acp?.assistant, !assistant.trimmed.isEmpty {
            text(assistant, highlight: bodyHighlight)
        } else if let acp = event.acp,
                  SessionEventLogic.isACPStateRunning(acp.state),
                  acp.id != currentSessionID {
            ChildRunLink(event: event, findHighlight: nil, onOpenSession: onOpenSession)
        }
    }

    private func assistantAddress(_ event: SessionEvent) -> MessageAddress {
        var address = event.messageAddress
        if connection?.isCloud == true {
            address.reactionID = event.messageID
        }
        return address
    }

    private func text(_ content: String, highlight: TextFindHighlight?) -> some View {
        StreamingMarkdownText(
            chunks: [],
            tail: content,
            streaming: active,
            findHighlight: highlight,
            documentCards: true,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .environment(\.messageText, content)
    }
}

extension EnvironmentValues {
    /// Opens a plugin's view from its transcript row. Nil where the thread's
    /// tools are not at hand, such as the feed.
    @Entry var openPluginView: OpenPluginViewAction?
}

/// Opens a plugin's view in its thread. Two actions for one thread are equal,
/// so a chat that redraws as an answer streams leaves its rows alone.
struct OpenPluginViewAction: Equatable {
    var sessionID: String
    var open: (PluginView) -> Void

    func callAsFunction(_ view: PluginView) {
        open(view)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID
    }
}

/// What Jaz showed in a thread or a bot's chat, as desktop's
/// `PresentedContent`: an artifact or a map inline, a plugin's view or the
/// canvas by name.
struct PresentedSurfaceView: View {
    var surface: PresentationEvent.Surface
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void
    var findHighlight: TextFindHighlight?

    var body: some View {
        switch surface {
        case let .artifact(artifact):
            ArtifactCard(
                artifact: artifact,
                onOpenFileReference: onOpenFileReference,
                onOpenURL: onOpenWebURL,
                onSendPrompt: onArtifactPrompt,
                findHighlight: findHighlight
            )
        case let .view(view):
            PresentedViewRow(view: view)
        case .canvas:
            PresentedPanelRow(title: "Canvas", hint: "Opens on desktop")
        case let .map(map):
            PlaceMapView(map: map, findHighlight: findHighlight)
        }
    }
}

/// Desktop's button for a plugin's view, which opens it.
private struct PresentedViewRow: View {
    @Environment(\.openPluginView) private var open

    var view: PluginView

    var body: some View {
        if let open {
            Button {
                open(view)
            } label: {
                PresentedPanelRow(title: view.title, hint: "Open")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityHint("Opens this view")
        } else {
            PresentedPanelRow(title: view.title)
        }
    }
}

/// Desktop's row for what it shows in its side panel, by the name it carries.
private struct PresentedPanelRow: View {
    var title: String
    var hint: String?

    var body: some View {
        HStack(spacing: 8) {
            LucideGlyph(icon: .layoutDashboard, size: 14)
                .foregroundStyle(JazTheme.ink3)
            Text(title)
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            if let hint {
                Text(hint)
                    .foregroundStyle(JazTheme.ink3)
                    .layoutPriority(1)
            }
        }
        .font(JazFont.ui(14))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .jazPanelBackground()
        .accessibilityElement(children: .combine)
    }
}

private struct ChildAgentHeader: View {
    var event: SessionEvent
    var findHighlight: TextFindHighlight?

    var body: some View {
        if let acp = event.acp {
            HStack(spacing: 6) {
                Text(highlightedInlineText(
                    AgentLabel.name(acp.agent),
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

    /// Desktop's byline names the run only by its title.
    private func headerTitle(_ acp: ACPEvent) -> String? {
        acp.title?.trimmed.nilIfEmpty
    }

    private func accessibilityLabel(_ acp: ACPEvent) -> String {
        [AgentLabel.name(acp.agent), headerTitle(acp), RelativeTime.string(from: event.at)]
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
            let label = "\(AgentLabel.name(acp.agent)) is working on \(childLabel(acp))"
            Button {
                onOpenSession(acp.id)
            } label: {
                HStack(spacing: 8) {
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
                        .font(.jazSystem(11, weight: .bold))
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

private struct ToolRunSummary: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        if !calls.isEmpty {
            ToolRunDisclosure(
                calls: calls,
                active: active,
                findHighlight: findHighlight,
                onOpenWebURL: onOpenWebURL
            )
        }
    }
}
