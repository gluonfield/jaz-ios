import Foundation

nonisolated enum TimelineItem: Identifiable, Hashable, Sendable {
    case message(ChatMessage)
    case event(SessionEvent, index: Int)
    case tools([ACPToolCall], key: String, at: String)
    /// An artifact `create_artifact` saved or holds for approval, lifted out
    /// of the tool run that made it so it shows as its own card.
    case app(AppDeliverable, callID: String, at: String)
    case compaction(ContextCompaction, key: String, at: String)

    var id: String {
        switch self {
        case let .message(message):
            if let sendID = message.displaySendID {
                return "sent:\(sendID)"
            }
            return "message:\(message.seq)"
        case let .event(event, index):
            return Self.stableEventID(event, index: index)
        case let .tools(_, key, _):
            return key
        case let .app(_, callID, _):
            return "app-\(callID)"
        case let .compaction(_, key, _):
            return key
        }
    }

    var at: String {
        switch self {
        case let .message(message): message.createdAt
        case let .event(event, _): event.at
        case let .tools(_, _, at): at
        case let .app(_, _, at): at
        case let .compaction(_, _, at): at
        }
    }

    var timeInterval: TimeInterval {
        ISODate.parse(at)?.timeIntervalSince1970 ?? 0
    }

    /// Tool runs are grouped by plugin, but an ACP snapshot can mix calls.
    var hasPluginCall: Bool {
        switch self {
        case let .tools(calls, _, _): calls.first?.pluginCall != nil
        case let .event(event, _): event.acp?.toolCalls?.contains { $0.pluginCall != nil } == true
        default: false
        }
    }

    private static func stableEventID(_ event: SessionEvent, index: Int) -> String {
        let surfaceKey = SessionEventLogic.surfaceKey(event)
        if !surfaceKey.isEmpty {
            return surfaceKey
        }
        if let seq = event.durableSequence { return "\(event.sessionID):\(seq)" }
        if ["acp_message", "acp_thought"].contains(event.type),
           let acpID = event.acp?.id,
           !acpID.isEmpty {
            return "\(event.type):\(acpID):\(event.sessionID):\(index)"
        }
        if let id = event.liveMCPAppID { return id }
        return "\(event.sessionID):\(event.type):live:\(index)"
    }
}

nonisolated struct TimelineTurn: Identifiable, Hashable, Sendable {
    var index: Int
    var opener: TimelineItem?
    var items: [TimelineItem]

    var id: String {
        if let opener {
            return "turn:\(opener.id)"
        }
        return "turn:\(index)"
    }

    func contains(itemID: String) -> Bool {
        opener?.id == itemID || items.contains { $0.id == itemID }
    }

    /// The agent's tool calls in this turn, from its events and tool runs.
    var toolCallIDs: Set<String> {
        Set(items.flatMap { item -> [String] in
            switch item {
            case let .tools(calls, _, _):
                calls.map(\.id)
            case let .app(_, callID, _):
                [callID]
            case let .event(event, _):
                (event.acp?.toolCalls ?? []).map(\.id)
            case .message, .compaction:
                []
            }
        })
    }
}

nonisolated struct TimelineBuild: Sendable {
    var items: [TimelineItem]
    var anchored: [TimelineItem]
    var turns: [TimelineTurn]
    var eventHeaderIDs: Set<String>
    var permissionResolutions: [String: ACPPermission]
    var pendingPermissionIDs: Set<String>
    var latestPlanEvent: [String: Int]
    var latestPlanSurface: PlanSurface?
    var latestPlanDecision: TimelinePlanDecision?
    var latestProgressSurface: PlanSurface?
    var isThinking: Bool
    /// The agent's latest activity is a compaction still under way.
    var isCompacting: Bool
    /// The provider's retry status while the thread's own run is still
    /// running: each of its envelopes carries it until the turn makes progress.
    var retrying: String?
    /// The thread's latest goal event, which outranks the goal it records.
    var latestGoal: TimelineGoal?
    /// Unanswered permission requests other than plan approvals, which the
    /// dock's plan card answers.
    var blockingPermissionIDs: Set<String>
}

nonisolated struct TimelinePlanDecision: Hashable, Sendable {
    var surface: PlanSurface
    var at: String
}

nonisolated enum TimelineBuilder {
    static func build(
        messages: [ChatMessage],
        events rawEvents: [SessionEvent],
        ownSnapshot: ACPJobSnapshot? = nil,
        childSnapshots: [ACPJobSnapshot] = [],
        liveEvents: [SessionEvent] = [],
        sessionID: String
    ) -> TimelineBuild {
        let prepared = preparedEvents(
            rawEvents: rawEvents,
            ownSnapshot: ownSnapshot,
            childSnapshots: childSnapshots,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
        let events = SessionEventLogic.placingMCPApps(separatingAnswers(prepared), messages: messages)
        var permissionResolutions: [String: ACPPermission] = [:]
        var latestPermissionRequest: [String: Int] = [:]
        var latestPlanEvent: [String: Int] = [:]
        var latestToolEvent: [String: Int] = [:]
        var latestPlanSurface: PlanSurface?
        var latestPlanDecision: TimelinePlanDecision?
        var latestProgressSurface: PlanSurface?

        for (index, event) in events.enumerated() {
            if event.type == "permission_request", let permission = event.permission {
                latestPermissionRequest[permission.id] = index
            }
            if event.type == "permission_response", let permission = event.permission {
                permissionResolutions[permission.id] = permission
            }
            if let acp = event.acp, SessionEventLogic.planSurface(from: event) != nil {
                latestPlanEvent[acp.id] = index
            }
            if let surface = SessionEventLogic.planSurface(from: event), surface.awaitingApproval {
                latestPlanSurface = surface
                latestPlanDecision = TimelinePlanDecision(surface: surface, at: event.at)
            }
            if let surface = SessionEventLogic.progressSurface(from: event),
               SessionEventLogic.taskSurfaceBelongsToSession(event, sessionID: sessionID) {
                latestProgressSurface = surface
            }
            if event.type == "acp", let acp = event.acp, acp.toolCalls?.isEmpty == false {
                latestToolEvent[acp.id] = index
            }
        }

        var pendingPermissionIDs: Set<String> = []
        var planApprovalIDs: Set<String> = []
        for event in events {
            if event.type == "permission_request", let id = event.permission?.id {
                pendingPermissionIDs.insert(id)
                if SessionEventLogic.isPlanApprovalPermission(event.permission) {
                    planApprovalIDs.insert(id)
                }
            }
            if event.type == "permission_response", let id = event.permission?.id {
                pendingPermissionIDs.remove(id)
            }
        }

        let renderedEvents = events.enumerated().compactMap { index, event -> (SessionEvent, Int)? in
            let event = SessionEventLogic.stripACPError(
                from: SessionEventLogic.stripProgressSignal(from: event)
            )
            if event.type == "assistant" || event.type == "permission_response" { return nil }
            if event.type == "permission_request", !SessionEventLogic.hasPermissionSurface(event.permission) {
                return nil
            }
            if event.type == "permission_request",
               let id = event.permission?.id,
               latestPermissionRequest[id] != index {
                return nil
            }
            if event.type == "mcp_app" { return event.presentedMCPApp == nil ? nil : (event, index) }
            if event.type == "artifact" { return event.presentation?.surface == nil ? nil : (event, index) }
            if let acp = event.acp {
                let hasPlan = SessionEventLogic.planSurface(from: event) != nil
                let hasSurface = (event.content?.isEmpty == false) ||
                    (acp.thought?.isEmpty == false) ||
                    (acp.toolCalls?.isEmpty == false) ||
                    (acp.images?.isEmpty == false) ||
                    hasPlan ||
                    SessionEventLogic.isACPStateRunning(acp.state) ||
                    (acp.error?.isEmpty == false)
                guard hasSurface else { return nil }
                if isWorkingLinkOnly(event) {
                    return nil
                }
                if hasPlan, latestPlanEvent[acp.id] != index, event.content?.isEmpty != false, acp.toolCalls?.isEmpty != false {
                    return nil
                }
                if event.type == "acp", acp.toolCalls?.isEmpty == false, latestToolEvent[acp.id] != index {
                    return (event.content?.isEmpty == false || hasPlan) ? (event, index) : nil
                }
            } else if SessionEventLogic.planSurface(from: event) == nil,
                      event.content?.isEmpty != false,
                      event.permission == nil {
                return nil
            }
            return (event, index)
        }

        let visibleMessages = messages.filter { $0.role == "user" || $0.role == "assistant" }
        let merged = liftApps(groupToolRuns(markCompactions(merge(messages: visibleMessages, events: renderedEvents))))
        let pendingCards = merged.filter { item in
            if case let .event(event, _) = item,
               event.type == "permission_request",
               let id = event.permission?.id {
                return pendingPermissionIDs.contains(id)
            }
            return false
        }
        let anchored = pendingCards
        let anchoredIDs = Set(anchored.map(\.id))
        let chronological = merged.filter { item in
            !anchoredIDs.contains(item.id)
        }
        let turns = splitTurns(chronological)
        let eventHeaderIDs = childEventHeaderIDs(in: chronological + anchored, sessionID: sessionID)
        let latestUserAt = messages.lazy
            .filter { $0.role == "user" }
            .compactMap { ISODate.parse($0.createdAt) }
            .max() ?? Date(timeIntervalSince1970: 0)
        let latestActivity = events.enumerated().filter { _, event in
            event.acp?.id == sessionID &&
                ["acp_thought", "acp_message", "acp_tool"].contains(event.type) &&
                ISODate.parse(event.at).map { $0 >= latestUserAt } == true
        }.max { lhs, rhs in
            SessionEventLogic.eventSortKey(lhs.element, sourceIndex: lhs.offset) <
                SessionEventLogic.eventSortKey(rhs.element, sourceIndex: rhs.offset)
        }?.element
        let ownStatus = events.last { $0.acp?.id == sessionID }?.acp
        let retrying = SessionEventLogic.normalized(ownStatus?.state) == "running"
            ? ownStatus?.error?.trimmed.nilIfEmpty
            : nil
        let latestGoal = events.reversed().lazy
            .filter { $0.sessionID == sessionID }
            .compactMap(TimelineGoal.init)
            .first

        return TimelineBuild(
            items: chronological,
            anchored: anchored,
            turns: turns,
            eventHeaderIDs: eventHeaderIDs,
            permissionResolutions: permissionResolutions,
            pendingPermissionIDs: pendingPermissionIDs,
            latestPlanEvent: latestPlanEvent,
            latestPlanSurface: latestPlanSurface,
            latestPlanDecision: latestPlanDecision,
            latestProgressSurface: latestProgressSurface,
            isThinking: latestActivity?.type == "acp_thought",
            isCompacting: latestActivity.flatMap(ContextCompaction.phase(of:)) == .running,
            retrying: retrying,
            latestGoal: latestGoal,
            blockingPermissionIDs: pendingPermissionIDs.subtracting(planApprovalIDs)
        )
    }

    static func latestProgressSurface(
        events rawEvents: [SessionEvent],
        ownSnapshot: ACPJobSnapshot? = nil,
        childSnapshots: [ACPJobSnapshot] = [],
        liveEvents: [SessionEvent] = [],
        sessionID: String
    ) -> PlanSurface? {
        let events = preparedEvents(
            rawEvents: rawEvents,
            ownSnapshot: ownSnapshot,
            childSnapshots: childSnapshots,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
        return events.reversed().compactMap { event -> PlanSurface? in
            guard SessionEventLogic.taskSurfaceBelongsToSession(event, sessionID: sessionID) else {
                return nil
            }
            return SessionEventLogic.progressSurface(from: event)
        }.first
    }

    private static func childEventHeaderIDs(in items: [TimelineItem], sessionID: String) -> Set<String> {
        var ids = Set<String>()
        var previousACP = ""
        for item in items {
            switch item {
            case .message:
                previousACP = ""
            case .tools, .app, .compaction:
                continue
            case let .event(event, _):
                guard let acp = event.acp else {
                    previousACP = ""
                    continue
                }
                if acp.id != sessionID, acp.id != previousACP {
                    ids.insert(item.id)
                }
                previousACP = acp.id
            }
        }
        return ids
    }

    private static func preparedEvents(
        rawEvents: [SessionEvent],
        ownSnapshot: ACPJobSnapshot?,
        childSnapshots: [ACPJobSnapshot],
        liveEvents: [SessionEvent],
        sessionID: String
    ) -> [SessionEvent] {
        var snapshotEvents: [SessionEvent] = []
        if let ownSnapshot {
            snapshotEvents += SessionEventLogic.acpSnapshotEvents(
                from: ownSnapshot,
                pageSessionID: sessionID,
                includeStatusOnly: false
            )
        }
        snapshotEvents += childSnapshots.flatMap {
            SessionEventLogic.acpSnapshotEvents(
                from: $0,
                pageSessionID: sessionID,
                includeStatusOnly: true
            )
        }
        let activePermissions = SessionEventLogic.activePermissionIDs(snapshotEvents + liveEvents)
        let sourcedEvents = (rawEvents + snapshotEvents + liveEvents).compactMap { rawEvent -> SessionEvent? in
            var event = rawEvent
            if event.acp?.id.trimmed.isEmpty == true {
                event.acp = nil
            }
            return SessionEventLogic.sanitizeParentChildACPEvent(event, pageSessionID: sessionID)
        }
        let coalesced = SessionEventLogic.transcript(sourcedEvents)
        return SessionEventLogic.resolveInactivePermissions(coalesced, activePermissionIDs: activePermissions)
    }

    /// Split only after projection and child filtering, but before a tool can
    /// become an app, compaction or activity row. Keep the answer's identity.
    private static func separatingAnswers(_ events: [SessionEvent]) -> [SessionEvent] {
        guard events.contains(where: { event in
            (event.type != "acp_message" || event.acp?.toolCalls?.isEmpty == false || event.content == nil)
                && event.acpAnswer != nil
        }) else { return events }
        var rows: [SessionEvent] = []
        rows.reserveCapacity(events.count)
        // A later tool-only update supersedes the call, not its earlier answer.
        var seenCalls = Set<String>()
        for var event in events.reversed() {
            guard let text = event.acpAnswer else {
                if event.type == "acp_tool", let calls = event.acp?.toolCalls {
                    seenCalls.formUnion(calls.map(\.id))
                }
                rows.append(event)
                continue
            }
            var answer = event
            if event.type == "acp_tool" { answer.projectionKey = nil }
            answer.type = "acp_message"
            answer.content = text
            answer.acp?.toolCalls = nil
            if let calls = event.acp?.toolCalls?.filter({ seenCalls.insert($0.id).inserted }), !calls.isEmpty {
                event.type = "acp_tool"
                event.content = nil
                event.acp?.toolCalls = calls
                event.acp?.assistant = nil
                event.acp?.assistantPhase = nil
                rows.append(event)
            }
            rows.append(answer)
        }
        return rows.reversed()
    }

    static func isCollapsibleWork(_ item: TimelineItem, timeline: TimelineBuild) -> Bool {
        guard !item.hasPluginCall else { return false }
        switch item {
        case .tools:
            return true
        case .message, .app, .compaction:
            return false
        case let .event(event, index):
            if event.type == "artifact" { return false }
            switch event.acp?.assistantPhase {
            case .commentary: return true
            case .partialAnswer, .finalAnswer: return false
            default: break
            }
            if event.type == "acp_thought" { return true }
            if event.type == "permission_request" {
                return !timeline.pendingPermissionIDs.contains(event.permission?.id ?? "")
            }
            if SessionEventLogic.planSurface(from: event) != nil {
                guard let acp = event.acp else { return false }
                return timeline.latestPlanEvent[acp.id] != index
            }
            return event.type == "acp" && (event.content ?? "").isEmpty
        }
    }

    static func classifyTurnItems(
        _ flow: [TimelineItem],
        timeline: TimelineBuild
    ) -> (work: [TimelineItem], result: [TimelineItem]) {
        let answerMap = flow.lastIndex(where: isMap)
        var work: [TimelineItem] = []
        var result: [TimelineItem] = []
        for (index, item) in flow.enumerated() {
            if isCollapsibleWork(item, timeline: timeline) || (index != answerMap && isMap(item)) {
                work.append(item)
            } else {
                result.append(item)
            }
        }
        return (work, result)
    }

    private static func isMap(_ item: TimelineItem) -> Bool {
        guard case let .event(event, _) = item, event.type == "artifact", case .map = event.presentation?.surface else {
            return false
        }
        return true
    }

    private static func merge(messages: [ChatMessage], events: [(SessionEvent, Int)]) -> [TimelineItem] {
        let timedMessages = messages.map { message in
            (message, ISODate.parse(message.createdAt)?.timeIntervalSince1970 ?? 0)
        }
        let timedEvents = events.map { entry in
            (entry.0, entry.1, ISODate.parse(entry.0.at)?.timeIntervalSince1970 ?? 0)
        }
        var out: [TimelineItem] = []
        var i = 0
        var j = 0
        while i < timedMessages.count || j < timedEvents.count {
            let messageEntry = i < timedMessages.count ? timedMessages[i] : nil
            let eventEntry = j < timedEvents.count ? timedEvents[j] : nil
            let messageTime = messageEntry?.1 ?? 0
            let eventTime = eventEntry?.2 ?? 0
            if let messageEntry, (eventEntry == nil || messageTime <= eventTime) {
                let message = messageEntry.0
                out.append(.message(message))
                i += 1
            } else if let eventEntry {
                out.append(.event(eventEntry.0, index: eventEntry.1))
                j += 1
            }
        }
        return out
    }

    /// An event reporting a compaction, as a tool call or as text, becomes a
    /// compaction item, so tool runs end before it rather than absorb it.
    private static func markCompactions(_ items: [TimelineItem]) -> [TimelineItem] {
        items.map { item in
            guard case let .event(event, _) = item,
                  let compaction = ContextCompaction.phase(of: event)
            else { return item }
            let key = event.acp?.toolCalls?.first.map { "compaction-\($0.id)" } ?? item.id
            return .compaction(compaction, key: key, at: event.at)
        }
    }

    /// Consecutive tool updates join one run, as desktop's activity entries:
    /// every call an update carries joins it, since calls made in parallel
    /// arrive together, and a call already on the run is updated in place.
    private static func groupToolRuns(_ items: [TimelineItem]) -> [TimelineItem] {
        var out: [TimelineItem] = []
        var calls: [ACPToolCall] = []
        var slots: [String: Int] = [:]
        var at = ""

        func flush() {
            guard !calls.isEmpty else { return }
            for group in ACPToolCall.groupedByPlugin(calls) {
                guard let first = group.first else { continue }
                out.append(.tools(group, key: "tools-\(first.id)", at: at))
            }
            calls.removeAll(keepingCapacity: true)
            slots.removeAll(keepingCapacity: true)
        }

        for item in items {
            guard case let .event(event, _) = item, event.type == "acp_tool",
                  let updates = event.acp?.toolCalls, !updates.isEmpty else {
                flush()
                out.append(item)
                continue
            }
            at = event.at
            for call in updates {
                if let index = slots[call.id] {
                    calls[index] = call
                } else {
                    slots[call.id] = calls.count
                    calls.append(call)
                }
            }
        }
        flush()
        return out
    }

    /// A published app leaves the tool run that made it and follows it as its
    /// own item, as desktop's `liftSavedApps`: once per call, after the run
    /// that last reported it. A failed save stays behind as an ordinary tool row.
    private static func liftApps(_ items: [TimelineItem]) -> [TimelineItem] {
        var latest: [String: (index: Int, app: AppDeliverable?)] = [:]
        for (index, item) in items.enumerated() {
            guard case let .tools(calls, _, _) = item else { continue }
            for call in calls {
                let app = AppTool.deliverable(for: call)
                if app != nil || latest[call.id] != nil {
                    latest[call.id] = (index, app)
                }
            }
        }
        guard !latest.isEmpty else { return items }
        return items.enumerated().flatMap { index, item -> [TimelineItem] in
            guard case let .tools(calls, key, at) = item else { return [item] }
            var work: [ACPToolCall] = []
            var cards: [TimelineItem] = []
            for call in calls {
                let saved = latest[call.id]
                if let saved, saved.index != index { continue }
                if let app = saved?.app {
                    cards.append(.app(app, callID: call.id, at: at))
                } else {
                    work.append(call)
                }
            }
            return (work.isEmpty ? [] : [.tools(work, key: key, at: at)]) + cards
        }
    }

    private static func splitTurns(_ items: [TimelineItem]) -> [TimelineTurn] {
        var turns: [TimelineTurn] = []
        for item in items {
            if case let .message(message) = item, message.role == "user" {
                turns.append(TimelineTurn(index: turns.count, opener: item, items: []))
                continue
            }
            if turns.isEmpty {
                turns.append(TimelineTurn(index: 0, opener: nil, items: []))
            }
            turns[turns.count - 1].items.append(item)
        }
        return turns
    }

    private static func isWorkingLinkOnly(_ event: SessionEvent) -> Bool {
        guard event.type == "acp",
              let acp = event.acp,
              SessionEventLogic.isACPStateRunning(acp.state)
        else { return false }
        return SessionEventLogic.planSurface(from: event) == nil &&
            event.content?.trimmed.isEmpty != false &&
            acp.thought?.trimmed.isEmpty != false &&
            acp.error?.trimmed.isEmpty != false &&
            acp.toolCalls?.isEmpty != false &&
            acp.images?.isEmpty != false
    }
}
