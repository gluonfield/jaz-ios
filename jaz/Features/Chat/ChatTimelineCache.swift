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

    /// The turns for just-sent messages this entry does not contain yet.
    /// Each carries the identity the rebuilt timeline gives the same
    /// message, so the bubble appears at once and the rebuild adopts it in
    /// place.
    func optimisticTurns(for users: [ChatMessage]) -> [TimelineTurn] {
        users
            .filter { messageItemIDs[$0.seq] == nil }
            .enumerated()
            .map { offset, user in
                TimelineTurn(index: timeline.turns.count + offset, opener: .message(user), items: [])
            }
    }

    func sections(for turn: TimelineTurn, active: Bool) -> [TurnSection] {
        if active {
            return TranscriptTurnSections.activeSections(for: turn)
        }
        return inactiveTurnSections[turn.id] ?? TranscriptTurnSections.activeSections(for: turn)
    }
}

final class ChatTimelineCache {
    /// Changes arriving together share one background rebuild, but a rebuild
    /// follows the previous one within this interval however steadily changes
    /// keep arriving: the backend streams text every 100 ms, and waiting for a
    /// quiet moment would hold the transcript until the agent paused.
    static let refreshInterval: Duration = .milliseconds(160)

    private var cachedFindSignature: ChatTimelineSignature?
    private var cachedFindGrouped = false
    private var cachedFindQuery = ""
    private var cachedFindMatches: [FindMatch] = []
    private var lastRefresh: ContinuousClock.Instant?

    func reset() {
        resetFindCache()
        lastRefresh = nil
    }

    /// How long a background rebuild waits before starting.
    func refreshDelay(now: ContinuousClock.Instant = .now) -> Duration {
        guard let lastRefresh else { return .zero }
        return max(.zero, Self.refreshInterval - lastRefresh.duration(to: now))
    }

    func recordRefresh(at instant: ContinuousClock.Instant = .now) {
        lastRefresh = instant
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
            inactiveTurnSections: TranscriptTurnSections.inactiveSectionsByTurnID(for: timeline)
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
    var syntheticUserSignatures: [LiveUserSignature] = []

    /// Whether this describes a later state of the same thread.
    func supersedes(_ other: ChatTimelineSignature) -> Bool {
        sessionID == other.sessionID &&
            detailRevision >= other.detailRevision &&
            liveEventRevision >= other.liveEventRevision &&
            self != other
    }
}

nonisolated struct ChatTimelineRequest: Sendable {
    var signature: ChatTimelineSignature
    var messages: [ChatMessage]
    var detail: ThreadDetail
    var liveEvents: [SessionEvent]
    var sessionID: String
    /// The sends an ungrouped thread draws below its transcript.
    var separate: [LiveTurnTimelineInput.SeparateTurn] = []
    var optimisticUsers: [ChatMessage] = []
    var deliveries: [Int: SentMessageDelivery] = [:]
}
