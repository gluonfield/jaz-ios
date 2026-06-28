import Foundation

nonisolated enum PlanStepState: String, Sendable {
    case pending
    case active
    case completed
}

nonisolated struct PlanSurface: Hashable, Sendable {
    var key: String
    var title: String
    var explanation: String?
    var entries: [PlanEntry]
    var awaitingApproval: Bool
    var approvalSessionID: String?
    // Permission-mode approval (Claude switch_mode style): approve/clarify must be
    // sent as an interactive-response option, not a free-text message. nil ⇒ the
    // plain message-mode approval used by `proposed_plan` events.
    var approvalRequestID: String? = nil
    var approveOptionID: String? = nil
    var clarifyOptionID: String? = nil
    var strikeCompleted: Bool
}

nonisolated struct ToolCallGroup: Identifiable, Hashable, Sendable {
    var key: String
    var label: String
    var calls: [ACPToolCall]

    var id: String { key }
}

nonisolated private struct EventSeqKey: Hashable {
    var sessionID: String
    var seq: Int
}

nonisolated enum SessionEventLogic {
    private static let maxProgressEntryContentLength = 240

    static func normalized(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isACPStateRunning(_ value: String?) -> Bool {
        ["running", "starting"].contains(normalized(value))
    }

    static func acpSnapshotEvents(
        from job: ACPJobSnapshot,
        pageSessionID: String,
        includeStatusOnly: Bool = false
    ) -> [SessionEvent] {
        if job.parentID == pageSessionID, job.parentVisible == false { return [] }

        let parentID = job.parentID?.trimmed.isEmpty == false ? job.parentID : pageSessionID
        let assistant = job.assistant?.trimmed.isEmpty == false ? job.assistant : nil
        let thought = job.thought?.trimmed.isEmpty == false ? job.thought : nil
        let error = job.error?.trimmed.isEmpty == false ? job.error : nil
        let hasSnapshotSurface = assistant != nil ||
            thought != nil ||
            error != nil ||
            job.plan?.isEmpty == false ||
            job.toolCalls?.isEmpty == false ||
            (includeStatusOnly && isACPStateRunning(job.state))

        var events: [SessionEvent] = []
        if hasSnapshotSurface {
            events.append(SessionEvent(
                seq: nil,
                sessionID: pageSessionID,
                type: "acp",
                content: assistant,
                acp: ACPEvent(
                    id: job.id,
                    slug: job.slug,
                    title: job.title,
                    parentID: parentID,
                    agent: job.acpAgent,
                    sessionID: job.acpSession,
                    state: job.state,
                    stopReason: job.stopReason,
                    assistant: assistant,
                    thought: thought,
                    error: error,
                    modes: job.modes,
                    plan: job.plan,
                    toolCalls: job.toolCalls,
                    permissions: job.permissions
                ),
                plan: nil,
                permission: nil,
                artifact: nil,
                at: job.updatedAt
            ))
        }

        guard isACPStateRunning(job.state) else { return events }
        for permission in job.permissions ?? [] where permissionIsPending(permission) {
            events.append(SessionEvent(
                seq: nil,
                sessionID: pageSessionID,
                type: "permission_request",
                content: nil,
                acp: nil,
                plan: nil,
                permission: permission,
                artifact: nil,
                at: job.updatedAt
            ))
        }
        return events
    }

    static func activePermissionIDs(_ events: [SessionEvent]) -> Set<String> {
        var active = Set<String>()
        for event in events {
            guard let id = event.permission?.id, !id.isEmpty else { continue }
            if event.type == "permission_request", permissionIsPending(event.permission) {
                active.insert(id)
            }
            if event.type == "permission_response" {
                active.remove(id)
            }
        }
        return active
    }

    static func resolveInactivePermissions(_ events: [SessionEvent], activePermissionIDs: Set<String>) -> [SessionEvent] {
        var resolved = Set<String>()
        for event in events where event.type == "permission_response" {
            if let id = event.permission?.id, !id.isEmpty {
                resolved.insert(id)
            }
        }

        var out: [SessionEvent] = []
        for event in events {
            out.append(event)
            guard event.type == "permission_request",
                  var permission = event.permission,
                  !permission.id.isEmpty,
                  !activePermissionIDs.contains(permission.id),
                  !resolved.contains(permission.id),
                  permissionIsPending(permission)
            else { continue }
            resolved.insert(permission.id)
            permission.status = "cancelled"
            var response = event
            response.type = "permission_response"
            response.permission = permission
            out.append(response)
        }
        return out
    }

    static func sanitizeParentChildACPEvent(_ event: SessionEvent, pageSessionID: String) -> SessionEvent? {
        guard var acp = event.acp,
              acp.parentID == pageSessionID,
              acp.id != pageSessionID
        else { return event }

        if event.type == "acp_message" || event.type == "acp_thought" || event.type == "acp_tool" {
            return nil
        }

        var next = event
        next.content = nil
        acp.assistant = nil
        acp.thought = nil
        acp.toolCalls = nil
        acp.permissions = nil
        next.acp = acp
        return next
    }

    static func isParentChildACPEvent(_ event: SessionEvent, pageSessionID: String) -> Bool {
        guard let acp = event.acp else { return false }
        return acp.parentID == pageSessionID && acp.id != pageSessionID
    }

    static func coalesce(_ events: [SessionEvent]) -> [SessionEvent] {
        var out: [SessionEvent] = []
        out.reserveCapacity(events.count)
        var seqIndexes: [EventSeqKey: Int] = [:]
        var coalesceIndexes: [String: Int] = [:]

        func clearIndexes(for event: SessionEvent, at index: Int) {
            if let seq = event.seq {
                let key = EventSeqKey(sessionID: event.sessionID, seq: seq)
                if seqIndexes[key] == index {
                    seqIndexes.removeValue(forKey: key)
                }
            }
            let key = eventCoalesceKey(event)
            if !key.isEmpty, coalesceIndexes[key] == index {
                coalesceIndexes.removeValue(forKey: key)
            }
        }

        func indexEvent(_ event: SessionEvent, at index: Int) {
            if let seq = event.seq {
                seqIndexes[EventSeqKey(sessionID: event.sessionID, seq: seq)] = index
            }
            let key = eventCoalesceKey(event)
            if !key.isEmpty {
                coalesceIndexes[key] = index
            }
        }

        for event in events {
            if let seq = event.seq {
                let key = EventSeqKey(sessionID: event.sessionID, seq: seq)
                if let index = seqIndexes[key] {
                    let next = preferredDuplicate(existing: out[index], incoming: event)
                    clearIndexes(for: out[index], at: index)
                    out[index] = next
                    indexEvent(next, at: index)
                    continue
                }
            }

            if let merged = mergeACPText(out.last, event) {
                let index = out.count - 1
                clearIndexes(for: out[index], at: index)
                out[index] = merged
                indexEvent(merged, at: index)
                continue
            }

            let key = eventCoalesceKey(event)
            if !key.isEmpty, let index = coalesceIndexes[key] {
                clearIndexes(for: out[index], at: index)
                out[index] = event
                indexEvent(event, at: index)
                continue
            }

            out.append(event)
            indexEvent(event, at: out.count - 1)
        }
        return out
    }

    static func planStepState(_ entry: PlanEntry) -> PlanStepState? {
        let status = normalized(entry.status)
        if status.isEmpty { return nil }
        if ["completed", "complete"].contains(status) { return .completed }
        if ["in_progress", "in-progress", "running"].contains(status) { return .active }
        return .pending
    }

    static func planSurface(from event: SessionEvent) -> PlanSurface? {
        approvalPlanSurface(from: event) ?? progressSurface(from: event)
    }

    // Mirrors the desktop frontend: a permission whose content is the plan text and
    // whose options include both an allow and a reject choice is a plan approval,
    // rendered as the plan surface rather than a generic permission prompt.
    static func isPlanApprovalPermission(_ permission: ACPPermission?) -> Bool {
        guard let permission,
              !normalized(permission.id).isEmpty,
              !normalized(permission.content).isEmpty
        else { return false }
        let options = permission.options ?? []
        return options.contains(where: isAllowPlanOption) && options.contains(where: isRejectPlanOption)
    }

    private static func isAllowPlanOption(_ option: ACPPermissionOption) -> Bool {
        normalized(option.kind).hasPrefix("allow") || option.id == "bypassPermissions" || option.id == "auto"
    }

    private static func isRejectPlanOption(_ option: ACPPermissionOption) -> Bool {
        normalized(option.kind).hasPrefix("reject") || option.id == "plan"
    }

    private static let approvePlanOptionPriority = ["bypassPermissions", "auto", "acceptEdits", "default"]

    private static func preferredOption(_ options: [ACPPermissionOption], ids: [String]) -> ACPPermissionOption? {
        for id in ids {
            if let option = options.first(where: { $0.id == id }) { return option }
        }
        return nil
    }

    /// Resolve which option ids implement vs. revise the plan, matching the frontend.
    static func planApprovalOptionIDs(_ permission: ACPPermission) -> (approve: String, clarify: String?)? {
        let options = permission.options ?? []
        guard let approve = preferredOption(options, ids: approvePlanOptionPriority)
            ?? options.first(where: { normalized($0.kind).hasPrefix("allow") })
        else { return nil }
        let clarify = preferredOption(options, ids: ["plan"])
            ?? options.first(where: { normalized($0.kind).hasPrefix("reject") })
        return (approve.id, clarify?.id)
    }

    static func approvalPlanSurface(from event: SessionEvent) -> PlanSurface? {
        if event.type == "proposed_plan", let plan = event.plan {
            let awaiting = plan.awaitingApproval == true
            return PlanSurface(
                key: "proposed_plan:\(event.sessionID)",
                title: "Proposed plan",
                explanation: plan.explanation ?? event.content,
                entries: plan.plan ?? [],
                awaitingApproval: awaiting,
                approvalSessionID: awaiting ? event.sessionID : nil,
                strikeCompleted: false
            )
        }
        if event.type == "permission_request",
           let permission = event.permission,
           isPlanApprovalPermission(permission),
           let approval = planApprovalOptionIDs(permission) {
            return PlanSurface(
                key: "approval_plan_permission:\(permission.id)",
                title: "Proposed plan",
                explanation: permission.content,
                entries: [],
                awaitingApproval: true,
                approvalSessionID: event.sessionID,
                approvalRequestID: permission.id,
                approveOptionID: approval.approve,
                clarifyOptionID: approval.clarify,
                strikeCompleted: false
            )
        }
        guard let acp = event.acp,
              let entries = acp.plan,
              !entries.isEmpty,
              acpAwaitingApproval(acp)
        else { return nil }
        return PlanSurface(
            key: "acp_plan:\(acp.id)",
            title: "Proposed plan",
            explanation: nil,
            entries: entries,
            awaitingApproval: true,
            approvalSessionID: acp.id,
            strikeCompleted: false
        )
    }

    static func progressSurface(from event: SessionEvent) -> PlanSurface? {
        if event.type == "plan_update", let plan = event.plan {
            guard let entries = progressEntries(plan.plan), !entries.isEmpty else { return nil }
            return PlanSurface(
                key: "progress:\(event.sessionID)",
                title: "Progress",
                explanation: plan.explanation,
                entries: entries,
                awaitingApproval: false,
                approvalSessionID: nil,
                strikeCompleted: true
            )
        }
        guard let acp = event.acp,
              let entries = progressEntries(acp.plan),
              !entries.isEmpty
        else {
            return nil
        }
        return PlanSurface(
            key: "progress:\(acp.id)",
            title: "Progress",
            explanation: nil,
            entries: entries,
            awaitingApproval: false,
            approvalSessionID: nil,
            strikeCompleted: false
        )
    }

    static func hasProgressSignal(_ event: SessionEvent) -> Bool {
        !progressSignalKey(event).isEmpty
    }

    static func progressSignalKey(_ event: SessionEvent) -> String {
        if event.type == "plan_update", event.plan != nil {
            return "progress:\(event.sessionID)"
        }
        if let acp = event.acp,
           acp.plan != nil,
           !acp.id.isEmpty {
            return "progress:\(acp.id)"
        }
        return ""
    }

    static func stripProgressSignal(from event: SessionEvent) -> SessionEvent {
        guard hasProgressSignal(event) else { return event }
        var next = event
        next.plan = nil
        if var acp = next.acp {
            acp.plan = nil
            next.acp = acp
        }
        return next
    }

    static func stripACPError(from event: SessionEvent) -> SessionEvent {
        guard event.acp?.error?.trimmed.isEmpty == false else { return event }
        var next = event
        if var acp = next.acp {
            acp.error = nil
            next.acp = acp
        }
        return next
    }

    static func taskSurfaceBelongsToSession(_ event: SessionEvent, sessionID: String) -> Bool {
        if let acp = event.acp {
            return acp.id == sessionID || acp.parentID == sessionID
        }
        return event.sessionID == sessionID
    }

    static func surfaceKey(_ event: SessionEvent) -> String {
        planSurface(from: event)?.key ?? eventCoalesceKey(event)
    }

    static func merge(_ previous: [SessionEvent], with event: SessionEvent) -> [SessionEvent] {
        if let seq = event.seq,
           let index = previous.firstIndex(where: { $0.seq == seq && $0.sessionID == event.sessionID }) {
            var next = previous
            next[index] = preferredDuplicate(existing: next[index], incoming: event)
            return next
        }
        if let merged = mergeACPText(previous.last, event) {
            var next = previous
            next[next.count - 1] = merged
            return next
        }
        let key = eventCoalesceKey(event)
        guard !key.isEmpty else { return previous + [event] }
        if let index = previous.firstIndex(where: { eventCoalesceKey($0) == key }) {
            var next = previous
            next[index] = event
            return next
        }
        return previous + [event]
    }

    static func combineSequentialACPText(_ events: [SessionEvent]) -> [SessionEvent] {
        var out: [SessionEvent] = []
        var lastSourceSeq = 0
        for event in events {
            let previous = out.last
            let contiguous = previous?.seq == nil || event.seq == nil || event.seq == lastSourceSeq + 1
            lastSourceSeq = event.seq ?? 0
            if contiguous, let merged = mergeACPText(previous, event) {
                out[out.count - 1] = merged
            } else {
                out.append(event)
            }
        }
        return out
    }

    static func hydrateEventLabels(_ payload: SessionMessagesPayload) -> [SessionEvent] {
        (payload.events ?? []).map { event in
            guard var acp = event.acp,
                  let named = payload.acpMeta?[acp.id]
            else { return event }
            var next = event
            acp.title = acp.title ?? named.title
            acp.slug = acp.slug.isEmpty ? (named.slug ?? "") : acp.slug
            next.acp = acp
            return next
        }
    }

    static func eventSortKey(_ event: SessionEvent, sourceIndex: Int) -> (Double, Int, Int) {
        let time = ISODate.parse(event.at)?.timeIntervalSince1970 ?? 0
        return (time, event.seq ?? 0, sourceIndex)
    }

    static func hasPermissionSurface(_ permission: ACPPermission?) -> Bool {
        guard let permission else { return false }
        if permission.questions?.isEmpty == false { return true }
        if permission.options?.isEmpty == false { return true }
        if permission.locations?.isEmpty == false { return true }
        return false
    }

    static func permissionIsPending(_ permission: ACPPermission?) -> Bool {
        guard let permission else { return false }
        let status = normalized(permission.status)
        return permission.selectedOptionID == nil &&
            !["selected", "cancelled", "approved", "rejected"].contains(status)
    }

    static func toolRunLabel(_ calls: [ACPToolCall]) -> String {
        let grouped = Dictionary(grouping: calls) { toolGroupKey($0) }
        let order = ["read", "search", "command", "edit", "image", "tool"]
        let phrases = order.compactMap { key -> String? in
            guard let count = grouped[key]?.count, count > 0 else { return nil }
            switch key {
            case "read": return "explored \(count) file\(count == 1 ? "" : "s")"
            case "search": return "searched \(count) time\(count == 1 ? "" : "s")"
            case "command": return "ran \(count) command\(count == 1 ? "" : "s")"
            case "edit": return "edited \(count) file\(count == 1 ? "" : "s")"
            case "image": return "viewed \(count) image\(count == 1 ? "" : "s")"
            default: return "used \(count) tool\(count == 1 ? "" : "s")"
            }
        }
        let label = phrases.joined(separator: ", ")
        return label.isEmpty ? "Used tool" : label.prefix(1).uppercased() + String(label.dropFirst())
    }

    static func toolCallGroups(_ calls: [ACPToolCall]) -> [ToolCallGroup] {
        let order = ["edit", "read", "search", "image", "command", "tool"]
        let grouped = Dictionary(grouping: calls) { toolGroupKey($0) }
        return order.compactMap { key -> ToolCallGroup? in
            guard let groupCalls = grouped[key], !groupCalls.isEmpty else { return nil }
            let failed = groupCalls.filter { normalized($0.status) == "failed" }.count
            let suffix = failed > 0 ? ", \(failed) failed" : ""
            return ToolCallGroup(
                key: key,
                label: "\(toolGroupBaseLabel(key, count: groupCalls.count))\(suffix)",
                calls: groupCalls
            )
        }
    }

    static func toolGroupKey(_ call: ACPToolCall) -> String {
        let title = call.title ?? call.id
        if title.range(of: #"^edit\s"#, options: [.regularExpression, .caseInsensitive]) != nil { return "edit" }
        if title.range(of: #"^read\s"#, options: [.regularExpression, .caseInsensitive]) != nil { return "read" }
        if title.range(of: #"^search\s"#, options: [.regularExpression, .caseInsensitive]) != nil { return "search" }
        if title.range(of: #"^view image\s"#, options: [.regularExpression, .caseInsensitive]) != nil { return "image" }
        if title.range(of: #"^(command\s+-v|npx\s|npm\s|bun\s|go\s|git\s|python3?\s|tidy\s|wc\s|rg\s)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "command"
        }
        return "tool"
    }

    private static func toolGroupBaseLabel(_ key: String, count: Int) -> String {
        let plural = count == 1 ? "" : "s"
        switch key {
        case "edit":
            return "Edited \(count) file\(plural)"
        case "read":
            return "Read \(count) file\(plural)"
        case "search":
            return "Searched \(count) time\(plural)"
        case "image":
            return "Viewed \(count) image\(plural)"
        case "command":
            return "Ran \(count) command\(plural)"
        default:
            return "Used \(count) tool\(plural)"
        }
    }

    private static func eventCoalesceKey(_ event: SessionEvent) -> String {
        let progressKey = progressSignalKey(event)
        if !progressKey.isEmpty { return progressKey }
        if let surface = planSurface(from: event) { return surface.key }
        if event.type == "acp", let acp = event.acp {
            if acp.toolCalls?.isEmpty == false { return "acp_tools:\(acp.id)" }
            if acp.error?.isEmpty == false { return "acp_error:\(acp.id)" }
            return "acp_status:\(acp.id)"
        }
        if event.type == "acp_tool",
           let acp = event.acp,
           let call = acp.toolCalls?.first {
            return "acp_tool:\(acp.id):\(call.id)"
        }
        if ["permission_request", "permission_response"].contains(event.type),
           let id = event.permission?.id {
            return "\(event.type):\(id)"
        }
        return ""
    }

    private static func progressEntries(_ entries: [PlanEntry]?) -> [PlanEntry]? {
        guard let entries else { return nil }
        var out: [PlanEntry] = []
        for entry in entries {
            let content = progressEntryContent(entry.content)
            guard !content.isEmpty else { return nil }
            out.append(PlanEntry(content: content, status: entry.status, priority: entry.priority))
        }
        return out
    }

    private static func progressEntryContent(_ content: String?) -> String {
        let text = content?.trimmed ?? ""
        guard !text.isEmpty,
              text.count <= maxProgressEntryContentLength,
              text.rangeOfCharacter(from: .newlines) == nil,
              !looksLikeMarkdownBlock(text)
        else {
            return ""
        }
        return text
    }

    private static func looksLikeMarkdownBlock(_ text: String) -> Bool {
        if text.hasPrefix("# ") ||
            text.hasPrefix("##") ||
            text.hasPrefix("- ") ||
            text.hasPrefix("* ") ||
            text.hasPrefix("+ ") ||
            text.hasPrefix("> ") ||
            text.hasPrefix("```") ||
            text.hasPrefix("|") {
            return true
        }
        return text.range(of: #"^\d+[.)]\s"#, options: .regularExpression) != nil
    }

    private static func acpAwaitingApproval(_ acp: ACPEvent) -> Bool {
        guard acp.plan?.isEmpty == false,
              let planModeID = acp.modes?.planModeID,
              acp.modes?.currentModeID == planModeID,
              !isACPStateRunning(acp.state)
        else { return false }
        return !(acp.plan ?? []).contains { planStepState($0) == .active }
    }

    private static func mergeACPText(_ previous: SessionEvent?, _ event: SessionEvent) -> SessionEvent? {
        guard var previous,
              canMergeACPText(previous, event),
              let eventACP = event.acp
        else { return nil }
        previous.seq = event.seq ?? previous.seq
        previous.at = event.at.isEmpty ? previous.at : event.at
        if event.type == "acp_message" {
            previous.content = (previous.content ?? "") + (event.content ?? "")
        }
        if var acp = previous.acp {
            acp.state = eventACP.state
            acp.stopReason = eventACP.stopReason ?? acp.stopReason
            acp.error = eventACP.error ?? acp.error
            if event.type == "acp_thought" {
                acp.thought = (previous.acp?.thought ?? "") + (event.acp?.thought ?? "")
            }
            previous.acp = acp
        }
        return previous
    }

    private static func canMergeACPText(_ previous: SessionEvent, _ event: SessionEvent) -> Bool {
        guard let previousACP = previous.acp,
              let eventACP = event.acp,
              previous.type == event.type,
              ["acp_message", "acp_thought"].contains(event.type)
        else { return false }
        return previousACP.id == eventACP.id
    }

    private static func preferredDuplicate(existing: SessionEvent, incoming: SessionEvent) -> SessionEvent {
        guard existing.type == incoming.type,
              ["acp_message", "acp_thought"].contains(existing.type),
              existing.acp?.id == incoming.acp?.id
        else { return incoming }
        return acpTextLength(existing) >= acpTextLength(incoming) ? existing : incoming
    }

    private static func acpTextLength(_ event: SessionEvent) -> Int {
        if event.type == "acp_message" { return event.content?.count ?? 0 }
        if event.type == "acp_thought" { return event.acp?.thought?.count ?? 0 }
        return 0
    }
}
