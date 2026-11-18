// Event-stream rendering: the timeline EventRow and its child-agent header,
// run links, nested messages, tool-run summaries and grouped tool disclosure.
// Extracted from the former TranscriptComponents grab-bag.

import SwiftUI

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
    var errorAction: ErrorNoticeAction? = nil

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
            ToolRunSummary(
                calls: calls,
                active: active,
                findHighlight: findHighlight,
                onOpenWebURL: onOpenWebURL
            )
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
    private func eventView(_ event: SessionEvent) -> some View {
        if let permission = event.permission, event.type == "permission_request",
           !SessionEventLogic.isPlanApprovalPermission(permission) {
            // Plan-approval permissions fall through to the plan surface below so
            // they render as the plan card, not a generic allow/reject prompt.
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
            // An event's ACP state is the job's state when it was recorded, so
            // every thought of a running turn reads "running". The liveness tail
            // below the transcript is the single live indicator.
            ThinkingDisclosure(
                text: thought,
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
            ToolRunSummary(
                calls: acp.toolCalls ?? [],
                active: active,
                findHighlight: findHighlight,
                onOpenWebURL: onOpenWebURL
            )
        } else if let acp = event.acp, acp.error?.isEmpty == false {
            ErrorNotice(message: acp.error ?? "Agent failed.", findHighlight: findHighlight, action: errorAction)
        } else if let content = event.content, !content.trimmed.isEmpty {
            BoundedMarkdownText(
                text: content,
                findHighlight: findHighlight,
                documentCards: true,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
            .environment(\.messageText, content)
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
            BoundedMarkdownText(
                text: content,
                findHighlight: findHighlight,
                documentCards: true,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
            .environment(\.messageText, content)
        }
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
