import Foundation

nonisolated struct ChatTimelineEntry: Sendable {
    var signature: ChatTimelineSignature
    var timeline: TimelineBuild
    var includedSendIDs: Set<UUID>
    var inactiveTurnSections: [String: [TurnSection]]

    /// The turns for just-sent messages this entry does not contain yet.
    /// Each carries the identity the rebuilt timeline gives the same
    /// message, so the bubble appears at once and the rebuild adopts it in
    /// place.
    func missingSentTurns(for users: [ChatMessage]) -> [TimelineTurn] {
        missingSentItems(for: users)
            .enumerated()
            .map { offset, item in
                TimelineTurn(index: timeline.turns.count + offset, opener: item, items: [])
            }
    }

    func missingSentItems(for users: [ChatMessage]) -> [TimelineItem] {
        users.compactMap { message in
            guard let sendID = message.displaySendID, !includedSendIDs.contains(sendID) else { return nil }
            return .message(message)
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
    private var cachedFindRunningTurnID: String?
    private var cachedFindQuery = FindQuery("")
    private var cachedFindMatches: [FindMatch] = []
    private var cachedAnchoredFindMatches: [FindMatch] = []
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
        let includedSendIDs = timeline.items.lazy.compactMap { item -> UUID? in
            guard case let .message(message) = item else { return nil }
            return message.displaySendID
        }
        return ChatTimelineEntry(
            signature: signature,
            timeline: timeline,
            includedSendIDs: Set(includedSendIDs),
            inactiveTurnSections: TranscriptTurnSections.inactiveSectionsByTurnID(for: timeline)
        )
    }

    func findMatches(
        entry: ChatTimelineEntry,
        query: FindQuery,
        groupTurns: Bool,
        runningTurnID: String?
    ) -> (history: [FindMatch], anchored: [FindMatch]) {
        if cachedFindSignature == entry.signature,
           cachedFindGrouped == groupTurns,
           cachedFindRunningTurnID == runningTurnID,
           cachedFindQuery == query {
            return (cachedFindMatches, cachedAnchoredFindMatches)
        }

        let timeline = entry.timeline
        let items = groupTurns ? timeline.turns.flatMap { turn in
            entry.sections(for: turn, active: turn.id == runningTurnID).flatMap { section in
                switch section {
                case let .item(item): [item]
                case let .work(items, _, _): items
                }
            }
        } : timeline.items
        func matches(_ items: [TimelineItem]) -> [FindMatch] {
            items.flatMap { item in
                let content = TranscriptFindContent(item: item, timeline: timeline, sessionID: entry.signature.sessionID)
                return Self.findMatches(id: item.id, content: content, query: query)
            }
        }
        cachedFindSignature = entry.signature
        cachedFindGrouped = groupTurns
        cachedFindRunningTurnID = runningTurnID
        cachedFindQuery = query
        cachedFindMatches = matches(items)
        cachedAnchoredFindMatches = matches(timeline.anchored)
        return (cachedFindMatches, cachedAnchoredFindMatches)
    }

    static func findMatches(id: String, content: TranscriptFindContent, query: FindQuery) -> [FindMatch] {
        (0..<content.count(query: query)).map { FindMatch(id: id, occurrence: $0) }
    }

    private func resetFindCache() {
        cachedFindSignature = nil
        cachedFindMatches = []
        cachedAnchoredFindMatches = []
    }

}

nonisolated struct ChatTimelineSignature: Equatable, Sendable {
    var sessionID: String
    var detailRevision: Int
    var liveEventRevision: Int
    var sentUsers: [ChatMessage] = []

    /// Whether this describes a later state of the same thread.
    func supersedes(_ other: ChatTimelineSignature) -> Bool {
        sessionID == other.sessionID &&
            detailRevision >= other.detailRevision &&
            liveEventRevision >= other.liveEventRevision &&
            (detailRevision > other.detailRevision || liveEventRevision > other.liveEventRevision)
    }
}

nonisolated struct ChatTimelineRequest: Sendable {
    var signature: ChatTimelineSignature
    var messages: [ChatMessage]
    var detail: ThreadDetail
    var liveEvents: [SessionEvent]
    var sessionID: String
    var deliveries: [UUID: SentMessageDelivery] = [:]
}
