import Foundation

/// The surface drawn for an event after applying transcript precedence.
/// Discovery uses the same choice so a hidden field cannot claim a hit.
enum TranscriptEventPresentation {
    case permission(ACPPermission)
    case plan(PlanSurface)
    case presented(PresentationEvent.Surface)
    case mcpApp(MCPAppEvent)
    case thought(String)
    case commentary(String)
    case images([ProjectedImage])
    case assistant(String)
    case tools([ToolRendering.DisplayGroup])
    case failure(String)
    case text(String)
    case childRun(id: String, label: String)
    case none

    init(event: SessionEvent, sessionID: String) {
        if event.type == "permission_request", let permission = event.permission,
           !SessionEventLogic.isPlanApprovalPermission(permission) {
            self = .permission(permission)
        } else if let plan = SessionEventLogic.planSurface(from: event) {
            self = .plan(plan)
        } else if event.type == "artifact", let surface = event.presentation?.surface {
            self = .presented(surface)
        } else if let app = event.presentedMCPApp {
            self = .mcpApp(app)
        } else if event.type == "acp_thought", let thought = event.acp?.thought {
            self = .thought(thought)
        } else if event.type == "acp_image", let images = event.acp?.images, !images.isEmpty {
            self = .images(images)
        } else if event.type == "acp_message", let content = event.content {
            self = event.acp?.assistantPhase == .commentary ? .commentary(content) : .assistant(content)
        } else if let calls = event.acp?.toolCalls, !calls.isEmpty,
                  !SessionEventLogic.isParentChildACPEvent(event, pageSessionID: sessionID) {
            self = .tools(ToolRendering.runs(calls))
        } else if let error = event.acp?.error, !error.isEmpty {
            self = .failure(error)
        } else if let content = event.content, !content.trimmed.isEmpty {
            self = .text(content)
        } else if let assistant = event.acp?.assistant, !assistant.trimmed.isEmpty {
            self = .text(assistant)
        } else if let acp = event.acp, SessionEventLogic.isACPStateRunning(acp.state), acp.id != sessionID {
            let task = acp.title?.trimmed.nilIfEmpty ?? acp.slug.trimmed.nilIfEmpty ?? "child task"
            self = .childRun(id: acp.id, label: "\(AgentLabel.name(acp.agent)) is working on \(task)")
        } else {
            self = .none
        }
    }
}
