import Foundation

struct FindMatch: Hashable, Sendable {
    var id: String
    var occurrence: Int
}

enum FindMatcher {
    static func cacheKey(for query: String) -> String {
        query
            .trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    static func matches(id: String, text: String, needle: String) -> [FindMatch] {
        let count = occurrenceCount(in: text, needle: needle)
        guard count > 0 else { return [] }
        return (0..<count).map { FindMatch(id: id, occurrence: $0) }
    }

    static func occurrenceCount(in haystack: String, needle: String) -> Int {
        let needle = needle.trimmed
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }

        var count = 0
        var cursor = haystack.startIndex
        while cursor < haystack.endIndex,
              let range = haystack.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: cursor..<haystack.endIndex
              ) {
            count += 1
            cursor = range.upperBound
        }
        return count
    }
}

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

nonisolated struct ChatTimelineEntry: Sendable {
    var signature: ChatTimelineSignature
    var timeline: TimelineBuild
    var messageItemIDs: [Int: String]
    var ungroupedVisibleCountsByMessage: [Int: Int]
    var groupedVisibleCountsByMessage: [Int: Int]
    var inactiveTurnSections: [String: [TurnSection]]

    func messageItemID(seq: Int) -> String? {
        messageItemIDs[seq]
    }

    func visibleHistoryCountToIncludeMessage(seq: Int, grouped: Bool) -> Int? {
        grouped ? groupedVisibleCountsByMessage[seq] : ungroupedVisibleCountsByMessage[seq]
    }

    func sections(for turn: TimelineTurn, active: Bool) -> [TurnSection] {
        if active {
            return Self.activeSections(for: turn)
        }
        return inactiveTurnSections[turn.id] ?? Self.activeSections(for: turn)
    }

    private static func activeSections(for turn: TimelineTurn) -> [TurnSection] {
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }
        sections += turn.items.map(TurnSection.item)
        return sections
    }
}

final class ChatTimelineCache {
    private var cachedEntry: ChatTimelineEntry?
    private var cachedFindSignature: ChatTimelineSignature?
    private var cachedFindGrouped = false
    private var cachedFindQuery = ""
    private var cachedFindMatches: [FindMatch] = []

    func reset() {
        cachedEntry = nil
        resetFindCache()
    }

    func entry(
        messages: [ChatMessage],
        detail: ThreadDetail,
        liveEvents: [SessionEvent],
        sessionID: String,
        detailRevision: Int,
        liveEventRevision: Int,
        syntheticMessageRevision: Int
    ) -> ChatTimelineEntry {
        let signature = ChatTimelineSignature(
            sessionID: sessionID,
            detailRevision: detailRevision,
            liveEventRevision: liveEventRevision,
            syntheticMessageRevision: syntheticMessageRevision,
            renderedMessageCount: messages.count
        )
        if let cachedEntry, cachedEntry.signature == signature {
            return cachedEntry
        }
        let entry = Self.buildEntry(
            messages: messages,
            detail: detail,
            liveEvents: liveEvents,
            sessionID: sessionID,
            signature: signature
        )
        cachedEntry = entry
        resetFindCache()
        return entry
    }

    nonisolated static func buildEntry(
        messages: [ChatMessage],
        detail: ThreadDetail,
        liveEvents: [SessionEvent],
        sessionID: String,
        signature: ChatTimelineSignature
    ) -> ChatTimelineEntry {
        let timeline = TimelineBuilder.build(
            messages: messages,
            events: detail.events,
            ownSnapshot: detail.ownACPSnapshot,
            childSnapshots: detail.acpChildren,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
        let derived = deriveTimelineLookups(timeline)
        return ChatTimelineEntry(
            signature: signature,
            timeline: timeline,
            messageItemIDs: derived.messageItemIDs,
            ungroupedVisibleCountsByMessage: derived.ungroupedVisibleCountsByMessage,
            groupedVisibleCountsByMessage: derived.groupedVisibleCountsByMessage,
            inactiveTurnSections: inactiveTurnSections(for: timeline)
        )
    }

    func findMatches(entry: ChatTimelineEntry, query: String, groupTurns: Bool) -> [FindMatch] {
        let needle = query.trimmed
        let cacheKey = FindMatcher.cacheKey(for: needle)
        guard !needle.isEmpty else { return [] }
        if cachedFindSignature == entry.signature,
           cachedFindGrouped == groupTurns,
           cachedFindQuery == cacheKey {
            return cachedFindMatches
        }

        let matches = Self.findMatches(timeline: entry.timeline, needle: needle, groupTurns: groupTurns)
        cachedFindSignature = entry.signature
        cachedFindGrouped = groupTurns
        cachedFindQuery = cacheKey
        cachedFindMatches = matches
        return matches
    }

    private func resetFindCache() {
        cachedFindSignature = nil
        cachedFindGrouped = false
        cachedFindQuery = ""
        cachedFindMatches = []
    }

    nonisolated private static func deriveTimelineLookups(_ timeline: TimelineBuild) -> (
        messageItemIDs: [Int: String],
        ungroupedVisibleCountsByMessage: [Int: Int],
        groupedVisibleCountsByMessage: [Int: Int]
    ) {
        var messageItemIDs: [Int: String] = [:]
        var ungrouped: [Int: Int] = [:]
        var grouped: [Int: Int] = [:]

        for (index, item) in timeline.items.enumerated() {
            guard case let .message(message) = item else { continue }
            messageItemIDs[message.seq] = item.id
            ungrouped[message.seq] = timeline.items.count - index
        }

        for item in timeline.anchored {
            guard case let .message(message) = item else { continue }
            messageItemIDs[message.seq] = item.id
        }

        for (index, turn) in timeline.turns.enumerated() {
            let visibleCount = timeline.turns.count - index
            if let opener = turn.opener, case let .message(message) = opener {
                grouped[message.seq] = visibleCount
            }
            for item in turn.items {
                guard case let .message(message) = item else { continue }
                grouped[message.seq] = visibleCount
            }
        }

        return (messageItemIDs, ungrouped, grouped)
    }

    nonisolated private static func inactiveTurnSections(for timeline: TimelineBuild) -> [String: [TurnSection]] {
        Dictionary(uniqueKeysWithValues: timeline.turns.map { turn in
            (turn.id, turnSections(for: turn, timeline: timeline))
        })
    }

    nonisolated private static func turnSections(for turn: TimelineTurn, timeline: TimelineBuild) -> [TurnSection] {
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }

        var work: [TimelineItem] = []
        let lastContentIndex = turn.items.lastIndex { item in
            if case let .event(event, _) = item {
                return event.content?.trimmed.isEmpty == false
            }
            return false
        } ?? -1

        func flushWork() {
            guard !work.isEmpty else { return }
            let batch = work
            work = []
            let start = turn.opener?.timeInterval ?? batch.first?.timeInterval ?? 0
            let end = batch.last?.timeInterval ?? start
            let key = "work:\(turn.index):\(sections.count):\(batch.first?.id ?? "")"
            sections.append(.work(batch, duration: max(0, end - start), key: key))
        }

        for (index, item) in turn.items.enumerated() {
            let collapsible = index < lastContentIndex &&
                TimelineBuilder.isCollapsibleWork(item, timeline: timeline)
            if collapsible {
                work.append(item)
            } else {
                flushWork()
                sections.append(.item(item))
            }
        }
        flushWork()
        return sections
    }

    private static func findMatches(timeline: TimelineBuild, needle: String, groupTurns: Bool) -> [FindMatch] {
        let anchoredMatches = timeline.anchored.flatMap { item in
            FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
        }
        if groupTurns {
            let turnMatches = timeline.turns.flatMap { turn -> [FindMatch] in
                var matches: [FindMatch] = []
                if let opener = turn.opener {
                    matches += FindMatcher.matches(id: opener.id, text: opener.searchableText, needle: needle)
                }
                matches += turn.items.flatMap { item in
                    FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
                }
                return matches
            }
            return turnMatches + anchoredMatches
        }
        let itemMatches = timeline.items.flatMap { item in
            FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
        }
        return itemMatches + anchoredMatches
    }
}

nonisolated struct ChatTimelineSignature: Equatable, Sendable {
    var sessionID: String
    var detailRevision: Int
    var liveEventRevision: Int
    var syntheticMessageRevision: Int
    var renderedMessageCount: Int
}

nonisolated struct ChatTimelineRequest: Sendable {
    var signature: ChatTimelineSignature
    var messages: [ChatMessage]
    var detail: ThreadDetail
    var liveEvents: [SessionEvent]
    var sessionID: String
}
