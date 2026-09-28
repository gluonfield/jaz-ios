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

nonisolated enum TranscriptTurnSections {
    static func activeSections(for turn: TimelineTurn) -> [TurnSection] {
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }
        sections += turn.items.map(TurnSection.item)
        return sections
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
