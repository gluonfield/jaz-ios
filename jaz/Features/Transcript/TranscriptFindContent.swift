import SwiftUI

/// Search the same reasoning and message sources as the transcript. Cards
/// with collapsed or non-text content expose matching fields beside the card.
struct TranscriptFindContent {
    enum Body {
        case plain(String)
        case markdown(String)

        func count(query: FindQuery) -> Int {
            switch self {
            case let .plain(text): query.ranges(in: MentionCodec.plainText(text)).count
            case let .markdown(text): MarkdownFindSource.count(in: text, query: query)
            }
        }
    }

    var reasoning = ""
    var body: Body?
    var details: [String] = []

    func count(query: FindQuery) -> Int {
        MarkdownFindSource.count(in: reasoning, query: query) +
            (body?.count(query: query) ?? 0) +
            MarkdownFindSource.countMatches(in: details, query: query)
    }

    func highlights(_ highlight: TextFindHighlight?) -> (
        reasoning: TextFindHighlight?, body: TextFindHighlight?, details: TextFindHighlight?
    ) {
        guard let highlight else { return (nil, nil, nil) }
        let reasoningCount = MarkdownFindSource.count(in: reasoning, query: highlight.matcher)
        let bodyCount = body?.count(query: highlight.matcher) ?? 0
        return (
            reasoningCount > 0 ? highlight : nil,
            bodyCount > 0 ? highlight.offset(by: reasoningCount) : nil,
            highlight.offset(by: reasoningCount + bodyCount)
        )
    }

    init(message: ChatMessage) {
        switch message.role {
        case "assistant":
            reasoning = message.displayReasoning
            body = .markdown(message.displayText)
            details = Self.tools(ToolRendering.displayGroups(blocks: message.blocks))
        case "user":
            body = .plain(message.displayText)
            details = message.blocks.filter { $0.type == "attachment" }.flatMap {
                let attachment = MessageAttachmentItem(block: $0)
                return [attachment.name, attachment.detail]
            }
        default:
            break
        }
    }

    init(live: LiveTurn) {
        reasoning = live.reasoning
        body = .markdown(live.assistant)
        details = Self.tools(ToolRendering.displayGroups(tools: live.tools)) + [live.responseError].compactMap { $0 }
    }

    init(item: TimelineItem, timeline: TimelineBuild, sessionID: String) {
        switch item {
        case let .message(message):
            self = Self(message: message)
        case let .event(event, _):
            if timeline.eventHeaderIDs.contains(item.id), let acp = event.acp {
                details += [AgentLabel.name(acp.agent), acp.title].compactMap { $0 }
            }
            if let permission = event.permission, event.type == "permission_request",
               !SessionEventLogic.isPlanApprovalPermission(permission) {
                details += [permission.title].compactMap { $0 }
                details += (permission.options ?? []).map(\.name)
                details += (permission.locations ?? []).map { location in
                    [location.path, location.line.map(String.init)].compactMap { $0 }.joined(separator: ":")
                }
                details += (permission.questions ?? []).flatMap { question in
                    [question.header, question.question].compactMap { $0 } +
                        (question.options ?? []).flatMap { [$0.label, $0.description].compactMap { $0 } }
                }
            } else if let surface = SessionEventLogic.planSurface(from: event) {
                details += [surface.title, surface.explanation].compactMap { $0 }
                details += surface.entries.map(\.content)
            } else if event.type == "artifact", let surface = event.presentation?.surface {
                details += Self.surface(surface)
            } else if event.type == "acp_thought", let thought = event.acp?.thought {
                reasoning = thought
            } else if event.type == "acp_image", event.acp?.images?.isEmpty == false {
                break
            } else if event.type == "acp_message", let content = event.content {
                body = .markdown(content)
            } else if let calls = event.acp?.toolCalls, !calls.isEmpty,
                      !SessionEventLogic.isParentChildACPEvent(event, pageSessionID: sessionID) {
                details += ToolRendering.findPassages(calls: calls)
            } else if let error = event.acp?.error, !error.isEmpty {
                details.append(error)
            } else if let content = event.content, !content.trimmed.isEmpty {
                body = .markdown(content)
            } else if let assistant = event.acp?.assistant, !assistant.trimmed.isEmpty {
                body = .markdown(assistant)
            } else if let acp = event.acp, SessionEventLogic.isACPStateRunning(acp.state), acp.id != sessionID {
                details += [AgentLabel.name(acp.agent), acp.title ?? acp.slug ?? acp.id]
            }
        case let .tools(calls, _, _):
            details = ToolRendering.findPassages(calls: calls)
        case let .app(app, _, _):
            details = [app.searchableText]
        case .compaction:
            details = ["Context compaction"]
        }
    }

    private static func surface(_ surface: PresentationEvent.Surface) -> [String] {
        switch surface {
        case let .artifact(artifact):
            return [artifact.title, artifact.artifactType, artifact.widgetCode].compactMap { $0 }
        case let .map(map):
            return [map.title] + map.places.flatMap { [$0.name, $0.category, $0.address, $0.note].compactMap { $0 } }
        case let .view(view):
            return [view.title]
        case .canvas:
            return ["Canvas"]
        }
    }

    private static func tools(_ groups: [ToolRendering.DisplayGroup<ACPToolCall>]) -> [String] {
        groups.flatMap { group in
            switch group {
            case let .run(_, calls): ToolRendering.findPassages(calls: calls)
            case let .artifact(_, call):
                ToolRendering.artifact(for: call).map { surface(.artifact($0)) } ?? [ToolRendering.invalidArtifactMessage]
            case let .app(_, app): [app.searchableText]
            }
        }
    }
}

struct TranscriptFindDetails: View, Equatable {
    var passages: [String]
    var highlight: TextFindHighlight?

    var body: some View {
        if let highlight, let excerpt = FindExcerpt.make(in: passages, highlight: highlight) {
            FindExcerptText(excerpt: excerpt, fontSize: 13)
        }
    }
}
