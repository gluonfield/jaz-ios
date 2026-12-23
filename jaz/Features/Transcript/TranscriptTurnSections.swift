import Foundation

nonisolated enum TurnSection: Identifiable, Sendable {
    case item(TimelineItem)
    case work([TimelineItem], duration: TimeInterval, key: String)

    var id: String {
        switch self {
        case let .item(item):
            return item.id
        case let .work(_, _, key):
            return key
        }
    }
}

nonisolated struct LiveActivity {
    var activeIDs: Set<String> = []
    var current: ACPToolCall?

    mutating func include(_ item: TimelineItem) {
        let calls: [ACPToolCall]
        switch item {
        case let .tools(group, _, _): calls = group
        case let .event(event, _): calls = event.acp?.toolCalls ?? []
        default: return
        }
        if let call = calls.last(where: { ToolRendering.isRunningToolStatus($0.status) }) {
            current = call
            activeIDs.insert(item.id)
        }
    }
}

nonisolated enum TranscriptTurnSections {
    static func activeSections(for turn: TimelineTurn) -> [TurnSection] {
        liveTurn(for: turn).sections
    }

    static func liveTurn(for turn: TimelineTurn) -> (sections: [TurnSection], activity: LiveActivity?) {
        var activity = LiveActivity()
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }
        // Keep visible answers in place as the activity history grows.
        var work: [TimelineItem] = []
        var insertion = sections.count
        for item in turn.items {
            if isActivityRow(item) && !item.hasPluginCall {
                activity.include(item)
                if work.isEmpty { insertion = sections.count }
                work.append(item)
            } else {
                sections.append(.item(item))
            }
        }
        guard let last = work.last else { return (sections, nil) }
        // A thought or commentary still streams when its disclosure is open.
        if case let .event(event, _) = last, isThoughtOrCommentary(event), last.id == turn.items.last?.id {
            activity.activeIDs.insert(last.id)
        }
        sections.insert(.work(work, duration: 0, key: "work:\(turn.id)"), at: insertion)
        return (sections, activity)
    }

    private static func isThoughtOrCommentary(_ event: SessionEvent) -> Bool {
        event.type == "acp_thought" || event.acp?.assistantPhase == .commentary
    }

    static func isActivityRow(_ item: TimelineItem) -> Bool {
        switch item {
        case .tools: return true
        case .message, .app, .compaction: return false
        case let .event(event, _):
            guard case nil = event.permission, event.type != "artifact", event.type != "error",
                  SessionEventLogic.planSurface(from: event) == nil else { return false }
            if isThoughtOrCommentary(event) { return true }
            return event.acp?.toolCalls?.isEmpty == false && (event.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func inactiveSections(for turn: TimelineTurn, timeline: TimelineBuild) -> [TurnSection] {
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }

        // One "Worked for" disclosure per turn holds all folded work, placed right
        // after the opener, so a shown message can't split the turn into a
        // staircase of tiny disclosures. Result items follow in order.
        let (workItems, resultItems) = TimelineBuilder.classifyTurnItems(turn.items, timeline: timeline)
        if !workItems.isEmpty {
            let start = turn.opener?.timeInterval ?? workItems.first?.timeInterval ?? 0
            let end = workItems.last?.timeInterval ?? start
            let key = "work:\(turn.id)"
            sections.append(.work(workItems, duration: max(0, end - start), key: key))
        }
        sections += resultItems.map(TurnSection.item)
        return sections
    }

    static func inactiveSectionsByTurnID(for timeline: TimelineBuild) -> [String: [TurnSection]] {
        Dictionary(uniqueKeysWithValues: timeline.turns.map { turn in
            (turn.id, inactiveSections(for: turn, timeline: timeline))
        })
    }
}

/// Vertical rhythm inside a turn. Consecutive thought and tool rows stack as
/// one activity block (their 44pt rows already separate them), rows sit close
/// to adjacent prose, and messages, text and cards keep the wider turn gap.
nonisolated enum TranscriptRhythm {
    static let turnGap: CGFloat = 28
    static let blockGap: CGFloat = 16
    static let rowToBlockGap: CGFloat = 6
    /// The live status line sits with the active turn, one row gap below it,
    /// rather than a full turn gap.
    static let statusLineInset = rowToBlockGap - turnGap

    static func isActivityRow(_ section: TurnSection) -> Bool {
        switch section {
        case .work:
            return true
        case let .item(item):
            return TranscriptTurnSections.isActivityRow(item)
        }
    }

    static func gap(before current: Bool, after previous: Bool?) -> CGFloat {
        guard let previous else { return 0 }
        switch (previous, current) {
        case (true, true):
            return 0
        case (false, false):
            return blockGap
        default:
            return rowToBlockGap
        }
    }

    static func gaps(for sections: [TurnSection]) -> [CGFloat] {
        gaps(sections.map(isActivityRow))
    }

    static func gaps(for items: [TimelineItem]) -> [CGFloat] {
        gaps(items.map(TranscriptTurnSections.isActivityRow))
    }

    /// Ungrouped transcripts list items without turn containers, so a user
    /// message opens a new turn with the turn gap.
    static func flatGaps(for items: [TimelineItem]) -> [CGFloat] {
        zip(items, gaps(for: items)).enumerated().map { index, pair in
            guard index > 0, case let .message(message) = pair.0, message.role == "user" else {
                return pair.1
            }
            return turnGap
        }
    }

    private static func gaps(_ rows: [Bool]) -> [CGFloat] {
        rows.indices.map { index in
            gap(before: rows[index], after: index == 0 ? nil : rows[index - 1])
        }
    }
}
