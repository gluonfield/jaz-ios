import Foundation

nonisolated struct ChatTimelineEntry: Sendable {
    let signature: ChatTimelineSignature
    let timeline: TimelineBuild
    private let includedSendIDs: Set<UUID>
    fileprivate let inactiveTurnSections: [String: [TurnSection]]
    fileprivate let runningLayout: RunningTurn?

    init(signature: ChatTimelineSignature, timeline: TimelineBuild) {
        self.signature = signature
        self.timeline = timeline
        includedSendIDs = Set(timeline.items.lazy.compactMap { item -> UUID? in
            guard case let .message(message) = item else { return nil }
            return message.displaySendID
        })
        inactiveTurnSections = TranscriptTurnSections.inactiveSectionsByTurnID(for: timeline)
        runningLayout = timeline.turns.last.map(RunningTurn.init)
    }

    func missingSentItems(for users: [ChatMessage]) -> [TimelineItem] {
        users.compactMap { message in
            guard let sendID = message.displaySendID, !includedSendIDs.contains(sendID) else { return nil }
            return .message(message)
        }
    }
}

/// Rendering, search and reply jumps must use the same section order, even
/// while a just-sent message is waiting for the next background rebuild.
nonisolated struct ChatTranscript {
    let entry: ChatTimelineEntry
    let grouped: Bool
    let missingItems: [TimelineItem]
    let runningTurn: RunningTurn?

    init(entry: ChatTimelineEntry, grouped: Bool, running: Bool, sentUsers: [ChatMessage]) {
        self.entry = entry
        self.grouped = grouped
        missingItems = entry.missingSentItems(for: sentUsers)
        // A new send owns the live slot, leaving every stored turn folded.
        runningTurn = grouped && running && missingItems.isEmpty ? entry.runningLayout : nil
    }

    var missingTurns: [TimelineTurn] {
        guard grouped else { return [] }
        return missingItems.enumerated().map { offset, item in
            TimelineTurn(index: entry.timeline.turns.count + offset, opener: item, items: [])
        }
    }

    func sections(for turn: TimelineTurn) -> [TurnSection] {
        if let runningTurn, turn.id == runningTurn.id { return runningTurn.sections }
        return entry.inactiveTurnSections[turn.id]
            ?? TranscriptTurnSections.inactiveSections(for: turn, timeline: entry.timeline)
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
            messages: detail.includingMissingRejections(in: messages),
            events: detail.events,
            ownSnapshot: detail.ownACPSnapshot(liveEvents: liveEvents),
            childSnapshots: detail.acpChildren,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
        return ChatTimelineEntry(signature: signature, timeline: timeline)
    }

    func findMatches(in transcript: ChatTranscript, query: FindQuery) -> ThreadFindMatches {
        let entry = transcript.entry
        let timeline = entry.timeline
        let key = FindKey(
            signature: entry.signature, query: query,
            groupTurns: transcript.grouped, runningTurnID: transcript.runningTurn?.id
        )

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
            let items = transcript.grouped ? timeline.turns.flatMap { turn in
                transcript.sections(for: turn).flatMap(\.searchItems)
            } : timeline.items
            stored = FindRows(history: rows(items), anchored: rows(timeline.anchored))
            cachedFind = (key, stored)
        }
        return ThreadFindMatches(stored.history + rows(transcript.missingItems) + stored.anchored)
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
    var deliveries: SentMessageDeliveries
}
