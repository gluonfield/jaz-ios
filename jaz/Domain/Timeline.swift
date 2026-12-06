import Foundation

nonisolated enum TimelineItem: Identifiable, Hashable, Sendable {
    case message(ChatMessage)
    case event(SessionEvent, index: Int)
    case tools([ACPToolCall], key: String, at: String)
    /// An app `publish_app` saved or holds for approval, lifted out of the
    /// tool run that made it so it shows as its own card.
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

    var searchableText: String {
        switch self {
        case let .message(message):
            return messageSearchableText(message)
        case let .tools(calls, _, _):
            return toolSearchableText(calls)
        case let .app(app, _, _):
            return app.searchableText
        case .compaction:
            return "Context compaction"
        case let .event(event, _):
            var parts: [String] = [event.type, event.content].compactMap { $0 }
            if let acp = event.acp {
                parts += [acp.agent, acp.title, acp.slug, acp.assistant, acp.thought, acp.error].compactMap { $0 }
                parts += (acp.plan ?? []).map(\.content)
                if let calls = acp.toolCalls, !calls.isEmpty {
                    parts.append(toolSearchableText(calls))
                }
            }
            if let plan = event.plan {
                parts.append(plan.explanation ?? "")
                parts += (plan.plan ?? []).map(\.content)
            }
            if let permission = event.permission {
                parts += [permission.title, permission.status, permission.selectedOptionID].compactMap { $0 }
                parts += (permission.options ?? []).map(\.name)
                parts += (permission.locations ?? []).map { location in
                    [location.path, location.line.map(String.init)].compactMap { $0 }.joined(separator: ":")
                }
                parts += (permission.questions ?? []).flatMap { question in
                    [question.header, question.question].compactMap { $0 } +
                        (question.options ?? []).flatMap { option in
                            [option.label, option.description].compactMap { $0 }
                        }
                }
            }
            switch event.presentation?.surface {
            case let .artifact(artifact):
                parts += [artifact.title, artifact.artifactType, artifact.widgetCode].compactMap { $0 }
                parts += artifact.loadingMessages ?? []
            case let .view(view):
                parts.append(view.title)
            case .canvas:
                parts.append("Canvas")
            case let .map(map):
                parts.append(map.title)
                parts += map.places.flatMap { [$0.name, $0.category, $0.address, $0.note].compactMap { $0 } }
            case nil:
                break
            }
            return parts.joined(separator: " ")
        }
    }

    private func toolSearchableText(_ calls: [ACPToolCall]) -> String {
        ToolRendering.searchableText(calls: calls)
    }

    private func messageSearchableText(_ message: ChatMessage) -> String {
        let textBlocks = message.blocks
            .filter { $0.type == "text" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let renderedText = textBlocks.isEmpty ? message.content : textBlocks

        let reasoningBlocks = message.blocks
            .filter { $0.type == "reasoning" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let renderedReasoning = reasoningBlocks.isEmpty ? (message.reasoning ?? "") : reasoningBlocks

        let attachmentText = message.blocks
            .filter { $0.type == "attachment" }
            .map { block in
                [
                    block.name ?? block.id,
                    block.size.map(timelineAttachmentSizeLabel)
                ]
                    .compactMap { $0?.trimmed }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }

        let toolText = ToolRendering.searchableText(
            groups: ToolRendering.displayGroups(blocks: message.blocks)
        )

        let ordered: [String]
        if message.role == "assistant" {
            ordered = [renderedReasoning, renderedText, toolText]
        } else {
            ordered = [renderedText] + attachmentText
        }

        return ordered
            .map(\.trimmed)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func stableEventID(_ event: SessionEvent, index: Int) -> String {
        let surfaceKey = SessionEventLogic.surfaceKey(event)
        if !surfaceKey.isEmpty {
            return surfaceKey
        }
        if ["acp_message", "acp_thought"].contains(event.type),
           let acpID = event.acp?.id,
           !acpID.isEmpty {
            return "\(event.type):\(acpID):\(event.sessionID):\(index)"
        }
        if let seq = event.seq {
            return "\(event.sessionID):\(seq)"
        }
        return "\(event.sessionID):\(event.type):live:\(index)"
    }
}

nonisolated private func timelineAttachmentSizeLabel(_ size: Int) -> String {
    if size < 1_024 { return "\(size) B" }
    if size < 1_024 * 1_024 { return "\(size / 1_024) KB" }
    return String(format: "%.1f MB", Double(size) / Double(1_024 * 1_024))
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
        let events = SessionEventLogic.combineSequentialACPText(
            preparedEvents(
                rawEvents: rawEvents,
                ownSnapshot: ownSnapshot,
                childSnapshots: childSnapshots,
                liveEvents: liveEvents,
                sessionID: sessionID
            )
        )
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
        let events = SessionEventLogic.combineSequentialACPText(
            preparedEvents(
                rawEvents: rawEvents,
                ownSnapshot: ownSnapshot,
                childSnapshots: childSnapshots,
                liveEvents: liveEvents,
                sessionID: sessionID
            )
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
        if var ownSnapshot {
            if eventsCoverOwnACP(rawEvents + liveEvents, acpID: ownSnapshot.id) {
                ownSnapshot.assistant = nil
                ownSnapshot.thought = nil
                ownSnapshot.toolCalls = nil
            }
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
        let sourcedEvents = (rawEvents + snapshotEvents + liveEvents).enumerated().compactMap { sourceIndex, rawEvent -> (SessionEvent, Int)? in
            var event = rawEvent
            if event.acp?.id.trimmed.isEmpty == true {
                event.acp = nil
            }
            guard let sanitized = SessionEventLogic.sanitizeParentChildACPEvent(event, pageSessionID: sessionID) else {
                return nil
            }
            return (sanitized, sourceIndex)
        }
        let sortedEvents = sourcedEvents
            .map { event, sourceIndex in
                (event: event, sortKey: SessionEventLogic.eventSortKey(event, sourceIndex: sourceIndex))
            }
            .sorted { lhs, rhs in
                if lhs.sortKey.0 != rhs.sortKey.0 { return lhs.sortKey.0 < rhs.sortKey.0 }
                if lhs.sortKey.1 != rhs.sortKey.1 { return lhs.sortKey.1 < rhs.sortKey.1 }
                return lhs.sortKey.2 < rhs.sortKey.2
            }
        let coalesced = SessionEventLogic.coalesce(sortedEvents.map(\.0))
        return SessionEventLogic.resolveInactivePermissions(coalesced, activePermissionIDs: activePermissions)
    }

    private static func eventsCoverOwnACP(_ events: [SessionEvent], acpID: String) -> Bool {
        events.contains { event in
            ["acp_message", "acp_thought", "acp_tool"].contains(event.type) &&
                event.acp?.id == acpID
        }
    }

    static func isCollapsibleWork(_ item: TimelineItem, timeline: TimelineBuild) -> Bool {
        switch item {
        case .tools:
            return true
        case .message, .app, .compaction:
            return false
        case let .event(event, index):
            if event.type == "artifact" { return false }
            if event.type == "acp_thought" || event.type == "acp_message" { return true }
            if event.type == "permission_request" {
                return !timeline.pendingPermissionIDs.contains(event.permission?.id ?? "")
            }
            if SessionEventLogic.planSurface(from: event) != nil {
                guard let acp = event.acp else { return false }
                return timeline.latestPlanEvent[acp.id] != index
            }
            if event.type == "acp" { return true }
            return false
        }
    }

    // MARK: - "Worked for Xs" turn classification
    //
    // Ported from the Electron frontend (session/timeline.ts). Split a completed
    // turn into the work that folds under one "Worked for Xs" disclosure and the
    // result items shown inline, preserving order. With no final-answer marker in
    // stored ACP text, terminal, artifact-linked, source-linked, structured, and
    // substantial text stays visible; short unstructured non-terminal text folds
    // as process narration. Classifying at turn scope — not per item — is what
    // stops a shown message from splitting work into a staircase of disclosures.
    static func classifyTurnItems(
        _ flow: [TimelineItem],
        timeline: TimelineBuild
    ) -> (work: [TimelineItem], result: [TimelineItem]) {
        // Pass 1: gather the turn-scope facts each text block needs. A text block
        // brackets an artifact when one sits between it and the adjacent text block.
        var artifactBracketed = Set<Int>()
        var sourceLinkedText = Set<Int>()
        var textIndices: [Int] = []
        var lastTextIndex = -1
        var prevTextIndex = -1
        var artifactSincePrevText = false
        var hasAnchor = false
        var hasWork = false
        // A turn's last map is the one its answer stands on. `show_map` asks
        // the agent to call it again when a place was located wrongly, so an
        // earlier map is a pin it went on to correct, and folds with the work
        // as a superseded plan does.
        let answerMap = flow.lastIndex(where: isMap)
        func isWork(_ index: Int) -> Bool {
            isCollapsibleWork(flow[index], timeline: timeline) || (index != answerMap && isMap(flow[index]))
        }
        for (index, item) in flow.enumerated() {
            if let text = itemTextContent(item) {
                textIndices.append(index)
                if isSourceNote(text) {
                    sourceLinkedText.insert(index)
                    if prevTextIndex >= 0 { sourceLinkedText.insert(prevTextIndex) }
                }
                if artifactSincePrevText {
                    artifactBracketed.insert(index)
                    if prevTextIndex >= 0 { artifactBracketed.insert(prevTextIndex) }
                }
                prevTextIndex = index
                lastTextIndex = index
                artifactSincePrevText = false
            } else if isWork(index) {
                hasWork = true
            } else if isOutcomeAnchor(item) {
                hasAnchor = true
                artifactSincePrevText = true
            }
        }
        if lastTextIndex >= 0,
           let lastText = itemTextContent(flow[lastTextIndex]),
           isLikelyProgressNarration(lastText),
           textIndices.count >= 2 {
            sourceLinkedText.insert(textIndices[textIndices.count - 2])
        }

        func showsText(_ index: Int) -> Bool {
            (!hasWork && !hasAnchor) ||           // a tool-less turn is pure answer
                index == lastTextIndex ||         // terminal answer
                artifactBracketed.contains(index) || // prose introducing/following an artifact
                sourceLinkedText.contains(index) || // sources/trailing progress belong with the answer
                hasAnswerWeight(itemTextContent(flow[index]) ?? "")
        }

        // Pass 2: partition in place. Artifacts other than a superseded map are
        // not work, so they fall through to results alongside pending
        // questions/task surfaces.
        var workItems: [TimelineItem] = []
        var resultItems: [TimelineItem] = []
        for (index, item) in flow.enumerated() {
            if itemTextContent(item) != nil {
                if showsText(index) { resultItems.append(item) } else { workItems.append(item) }
            } else if isWork(index) {
                workItems.append(item)
            } else {
                resultItems.append(item)
            }
        }
        return (workItems, resultItems)
    }

    // An assistant text block: a non-artifact event carrying answer text. Messages
    // and tool runs are not text blocks; artifacts render their own surface.
    private static func itemTextContent(_ item: TimelineItem) -> String? {
        guard case let .event(event, _) = item, event.type != "artifact" else { return nil }
        let trimmed = event.content?.trimmed ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    // An item that reads as produced output rather than process: an artifact
    // or a published app.
    private static func isOutcomeAnchor(_ item: TimelineItem) -> Bool {
        switch item {
        case .app: true
        case let .event(event, _): event.type == "artifact"
        case .message, .tools, .compaction: false
        }
    }

    private static func isMap(_ item: TimelineItem) -> Bool {
        guard case let .event(event, _) = item, event.type == "artifact", case .map = event.presentation?.surface else {
            return false
        }
        return true
    }

    // Substance markers that separate an answer from a one-line preamble: a
    // heading, list, table row, display math, or more than one paragraph.
    private static func hasAnswerStructure(_ text: String) -> Bool {
        let patterns = [
            "(^|\\n)\\s{0,3}#{1,6}\\s",        // heading
            "(^|\\n)\\s*([-*+]|\\d+\\.)\\s",   // bullet or numbered list
            "(^|\\n)\\s*\\|.*\\|",             // table row
            "\\\\\\[|\\$\\$"                    // display math: \[ or $$
        ]
        for pattern in patterns where text.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        return text.contains("\n\n") // multiple paragraphs
    }

    private static let progressNarrationPattern =
        "\\b(?:let me|i(?:'|’)ll|i will|i(?:'|’)m going to|i am going to|i(?:'|’)m (?:checking|running|opening|editing|installing|starting|staging|committing|doing|using|narrowing|tightening|changing))\\b"

    private static func hasAnswerWeight(_ text: String) -> Bool {
        text.count >= 400 || hasAnswerStructure(text)
    }

    private static func isLikelyProgressNarration(_ text: String) -> Bool {
        if hasAnswerWeight(text) { return false }
        return text.range(of: progressNarrationPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isSourceNote(_ text: String) -> Bool {
        text.range(of: "^sources?:\\s", options: [.regularExpression, .caseInsensitive]) != nil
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
        for item in items {
            guard case let .event(event, _) = item,
                  event.type == "acp_tool",
                  let updates = event.acp?.toolCalls,
                  let first = updates.first
            else {
                out.append(item)
                continue
            }
            var calls: [ACPToolCall] = []
            var key = "tools-\(first.id)"
            if let last = out.last, case let .tools(existingCalls, existingKey, _) = last {
                calls = existingCalls
                key = existingKey
                out.removeLast()
            }
            for call in updates {
                if let index = calls.firstIndex(where: { $0.id == call.id }) {
                    calls[index] = call
                } else {
                    calls.append(call)
                }
            }
            out.append(.tools(calls, key: key, at: event.at))
        }
        return out
    }

    /// A published app leaves the tool run that made it and follows it as its
    /// own item, as desktop's `liftSavedApps`: once per call, after the run
    /// that last reported it. A failed save stays behind as an ordinary tool row.
    private static func liftApps(_ items: [TimelineItem]) -> [TimelineItem] {
        var apps: [String: (run: String, app: AppDeliverable)] = [:]
        for case let .tools(calls, key, _) in items {
            for call in calls {
                if let app = AppTool.deliverable(for: call) {
                    apps[call.id] = (key, app)
                }
            }
        }
        guard !apps.isEmpty else { return items }
        return items.flatMap { item -> [TimelineItem] in
            guard case let .tools(calls, key, at) = item else { return [item] }
            let work = calls.filter { apps[$0.id] == nil }
            guard work.count != calls.count else { return [item] }
            let lifted = calls.compactMap { call -> TimelineItem? in
                guard let found = apps[call.id], found.run == key else { return nil }
                return .app(found.app, callID: call.id, at: at)
            }
            return (work.isEmpty ? [] : [.tools(work, key: key, at: at)]) + lifted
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
