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

    private struct FindKey: Equatable {
        var signature: ChatTimelineSignature
        var query: FindQuery
        var groupTurns: Bool
        var runningTurnID: String?
    }

    private struct FindRows {
        var history: [ThreadFindMatches.Row]
        var anchored: [ThreadFindMatches.Row]
    }

    private var cachedFind: (key: FindKey, rows: FindRows)?
    private var lastRefresh: ContinuousClock.Instant?

    func reset() {
        cachedFind = nil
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
        runPolicy: ChatRunPolicy,
        sentUsers: [ChatMessage],
        liveTurns: [LiveTurn]
    ) -> ThreadFindMatches {
        let missing = entry.missingSentItems(for: sentUsers)
        let running = groupTurns
            ? RunningTurn(turns: entry.timeline.turns + entry.missingSentTurns(for: sentUsers), policy: runPolicy)
            : nil
        let key = FindKey(signature: entry.signature, query: query, groupTurns: groupTurns, runningTurnID: running?.id)
        let timeline = entry.timeline

        func rows(_ items: [TimelineItem]) -> [ThreadFindMatches.Row] {
            items.compactMap { item in
                let content = TranscriptFindContent(item: item, timeline: timeline, sessionID: entry.signature.sessionID)
                let count = content.count(query: query)
                return count > 0 ? .init(id: item.id, count: count) : nil
            }
        }

        let stored: FindRows
        if let cachedFind, cachedFind.key == key {
            stored = cachedFind.rows
        } else {
            let items = groupTurns ? timeline.turns.flatMap { turn in
                entry.sections(for: turn, active: turn.id == running?.id).flatMap(\.searchItems)
            } : timeline.items
            stored = FindRows(history: rows(items), anchored: rows(timeline.anchored))
            cachedFind = (key, stored)
        }
        let live = groupTurns ? [] : liveTurns.map { turn in
            ThreadFindMatches.Row(id: turn.assistantFindID, count: TranscriptFindContent(live: turn).count(query: query))
        }
        return ThreadFindMatches(stored.history + rows(missing) + live + stored.anchored)
    }
}

private extension TurnSection {
    var searchItems: [TimelineItem] {
        switch self {
        case let .item(item): [item]
        case let .work(items, _, _): items
        }
    }
}

extension LiveTurn {
    var assistantFindID: String { "live-turn:assistant:\(sendID.uuidString)" }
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
