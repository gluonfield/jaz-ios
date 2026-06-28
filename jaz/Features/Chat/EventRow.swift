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
            BoundedMarkdownText(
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
                        .font(.jazSystem(10, weight: .bold))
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
