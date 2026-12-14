import Foundation

nonisolated struct TranscriptHistoryCursor: Codable, Hashable, Sendable {
    var beforeMessageSeq: Int
    var beforeEventSeq: Int
    var historyRevision: Int
    var beforeSeq: Int?

    init(beforeMessageSeq: Int, beforeEventSeq: Int, historyRevision: Int, beforeSeq: Int?) {
        self.beforeMessageSeq = beforeMessageSeq
        self.beforeEventSeq = beforeEventSeq
        self.historyRevision = historyRevision
        self.beforeSeq = beforeSeq
    }

    init?(payload: SessionMessagesPayload) {
        guard payload.hasEarlier == true,
              let revision = payload.historyRevision,
              (payload.oldestSeq ?? 0) > 0 ||
                (revision > 0 && ((payload.beforeMessageSeq ?? 0) > 0 || (payload.beforeEventSeq ?? 0) > 0))
        else {
            return nil
        }
        beforeMessageSeq = payload.beforeMessageSeq ?? 0
        beforeEventSeq = payload.beforeEventSeq ?? 0
        historyRevision = revision
        beforeSeq = payload.oldestSeq
    }
}

extension ThreadDetail {
    var rejections: [String: String] {
        (outbox ?? []).reduce(into: [:]) { $0[$1.clientRequestID] = $1.error }
    }

    /// A cached or paged transcript can lack the original rejected prompt.
    /// Keep its placeholder out of persisted history and the sync cursor.
    nonisolated func includingMissingRejections(in messages: [ChatMessage]) -> [ChatMessage] {
        guard let outbox, outbox.contains(where: { $0.error != nil }) else { return messages }
        var present = Set(messages.lazy.filter { $0.role == "user" }.compactMap(\.deliveryRequestID))
        var rows = messages
        var seq = messages.lazy.map(\.seq).max() ?? 0
        for entry in outbox where entry.error != nil && present.insert(entry.clientRequestID).inserted {
            seq += 1
            var row = ChatMessage(seq: seq, role: "user", content: entry.text,
                                  createdAt: entry.createdAt, clientMessageID: entry.clientRequestID)
            row.isProvisional = true
            rows.append(row)
        }
        return rows
    }

    mutating func prependHistory(_ payload: SessionMessagesPayload) {
        guard historyRevision == payload.historyRevision else {
            return
        }
        messages = Self.mergeMessages(payload.messages ?? [], messages)
        events = Self.mergeEventPages(payload.events ?? [], events)
        hasEarlier = payload.hasEarlier == true
        historyCursor = TranscriptHistoryCursor(payload: payload)
    }

    /// True when a cached Local thread carries enough revision/sequence metadata
    /// to render immediately and verify freshness via a lightweight session check.
    var canWarmSyncLocally: Bool {
        historyRevision != nil && latestEventSeq != nil
    }

    /// The monotonic sequence cursor used for `after_seq` delta sync against both Local and Cloud.
    var deltaSyncCursor: Int? {
        replayCursor ?? serverHead ?? latestEventSeq
    }

    /// True when this cached snapshot carries both a positive `history_revision`
    /// and a sequence cursor suitable for `after_seq` incremental sync.
    var canDeltaSync: Bool {
        guard let revision = historyRevision, revision > 0 else {
            return false
        }
        return deltaSyncCursor != nil
    }

    /// Merges a server `after_seq` delta payload onto this cached transcript while
    /// preserving earlier messages, events, `hasEarlier`, and `historyCursor`.
    mutating func applyDeltaPayload(_ payload: SessionMessagesPayload, requestedAfterSeq: Int) {
        session = payload.session
        outbox = payload.outbox

        let deltaMessages = payload.messages ?? []
        if !deltaMessages.isEmpty {
            messages = Self.mergeMessages(messages, deltaMessages)
        }
        let deltaEvents = payload.events ?? []
        if !deltaEvents.isEmpty {
            events = Self.mergeEventPages(events, deltaEvents)
        }
        if let incomingActivity = payload.activity, !incomingActivity.isEmpty {
            activity = incomingActivity
        }

        if let nextState = payload.acpState { acpState = nextState }
        if let nextOp = payload.acpActiveOperation { acpActiveOperation = nextOp }
        if let nextAssistant = payload.acpAssistant { acpAssistant = nextAssistant }
        if let nextThought = payload.acpThought { acpThought = nextThought }
        if let nextModes = payload.acpModes { acpModes = nextModes }
        if let nextPlan = payload.acpPlan { acpPlan = nextPlan }
        if let nextToolCalls = payload.acpToolCalls { acpToolCalls = nextToolCalls }
        if let nextPermissions = payload.acpPermissions { acpPermissions = nextPermissions }
        acpError = payload.acpError
        if let nextChildren = payload.acpChildren { acpChildren = nextChildren }

        if let revision = payload.historyRevision {
            historyRevision = revision
        }
        if let latest = payload.latestEventSeq {
            latestEventSeq = max(latestEventSeq ?? 0, latest)
        }
        if let head = payload.serverHead {
            serverHead = max(serverHead ?? 0, head)
        }
        if let cursor = payload.replayCursor ?? payload.lastSeq {
            replayCursor = max(replayCursor ?? 0, cursor)
        }
        historyValidators = payload.historyValidators
        let advancedHead = deltaSyncCursor ?? requestedAfterSeq
        if advancedHead == requestedAfterSeq, let nextTag = payload.etag {
            etag = nextTag
            etagAfterSeq = requestedAfterSeq
        } else {
            etag = nil
            etagAfterSeq = nil
        }

        sessionUpdated = ParsedTimestamp(raw: session.updatedAt)
        latestActivity = Self.latestActivity(events: events, activity: activity)
        latestUserMessage = Self.latestUserMessage(messages: messages)
    }

    /// True when the server's transcript history revision diverged from a cached
    /// snapshot (for example after compaction or repair), requiring a clean replace
    /// instead of merging stale cached history.
    func hasRevisionMismatch(with previous: ThreadDetail) -> Bool {
        guard let current = historyRevision,
              let prior = previous.historyRevision
        else {
            return false
        }
        return current != prior
    }

    /// Merges incremental SSE events into the cached transcript in O(N) time and
    /// advances sync cursors monotonically. Returns true when transcript state changed.
    @discardableResult
    mutating func applyIncrementalEvents(_ incoming: [SessionEvent], cursor: Int? = nil) -> Bool {
        var changed = false
        var maxSeq = cursor ?? 0
        for event in incoming {
            if let seq = event.seq {
                maxSeq = max(maxSeq, seq)
            }
        }
        if !incoming.isEmpty {
            let merged = SessionEventLogic.coalesce(events + incoming)
            if merged != events {
                events = merged
                latestActivity = Self.latestActivity(events: events, activity: activity)
                changed = true
            }
        }
        if maxSeq > 0 {
            if let existing = latestEventSeq {
                if maxSeq > existing {
                    latestEventSeq = maxSeq
                    changed = true
                }
            } else {
                latestEventSeq = maxSeq
                changed = true
            }
            if let existingHead = serverHead, maxSeq > existingHead {
                serverHead = maxSeq
                changed = true
            }
            if let existingReplay = replayCursor, maxSeq > existingReplay {
                replayCursor = maxSeq
                changed = true
            }
        }
        if changed {
            etag = nil
            etagAfterSeq = nil
        }
        return changed
    }

    mutating func preserveHistory(from previous: ThreadDetail) {
        if hasRevisionMismatch(with: previous) {
            return
        }
        if replayCursor != nil, previous.replayCursor != nil {
            preserveCheckpointedHistory(from: previous)
            return
        }
        // Bot chat events are individual records, unlike a worker's projected
        // text runs. Their page boundary moves as new posts arrive and there
        // may be no user-message rows at all.
        if session.sourceType == "bot" {
            preserveChatHistory(from: previous)
            return
        }
        guard let revision = historyRevision,
              revision == previous.historyRevision,
              latestPageEventBoundary == previous.latestPageEventBoundary,
              let firstMessage = messages.first?.seq,
              previous.messages.contains(where: { $0.seq == firstMessage })
        else {
            return
        }
        messages = Self.mergeMessages(previous.messages, messages)
        // HTTP text events are complete snapshots for their page, even when
        // they carry projection_op=append. Keep older pages as separate chunks
        // and replace the latest page instead of appending its refreshed text.
        // A moved event boundary can bisect a text run, so that refresh uses the
        // server's new cursor and lets earlier pages be fetched again.
        let earlierEvents = previous.events.filter {
            guard let sequence = $0.seq else { return false }
            return sequence < latestPageEventBoundary
        }
        events = Self.mergeEventPages(earlierEvents, events)
        hasEarlier = previous.hasEarlier
        historyCursor = previous.historyCursor
    }

    private mutating func preserveCheckpointedHistory(from previous: ThreadDetail) {
        guard let checkpoint = previous.replayCursor,
              let revision = historyRevision, revision == previous.historyRevision,
              previous.latestPageEventBoundary > 0,
              latestPageEventBoundary >= previous.latestPageEventBoundary,
              latestPageEventBoundary - 1 <= checkpoint else { return }
        messages = Self.mergeMessages(previous.messages, messages)
        let earlierEvents = previous.events.filter { ($0.seq ?? Int.max) < latestPageEventBoundary }
        events = Self.mergeEventPages(earlierEvents, events)
        hasEarlier = previous.hasEarlier
        historyCursor = previous.historyCursor
    }

    private mutating func preserveChatHistory(from previous: ThreadDetail) {
        guard let revision = historyRevision, revision == previous.historyRevision else { return }
        let previousIDs = Set(previous.events.map(Self.pageEventID))
        let previousSequences = Set(previous.messages.map(\.seq))
        let eventsOverlap = events.isEmpty || previous.events.isEmpty || events.contains { previousIDs.contains(Self.pageEventID($0)) }
        let messagesOverlap = messages.isEmpty || previous.messages.isEmpty || messages.contains { previousSequences.contains($0.seq) }
        guard eventsOverlap && messagesOverlap else { return }
        messages = Self.mergeMessages(previous.messages, messages)
        events = Self.mergeEventPages(previous.events, events)
        hasEarlier = previous.hasEarlier
        historyCursor = previous.historyCursor
    }

    private static func mergeEventPages(_ earlier: [SessionEvent], _ later: [SessionEvent]) -> [SessionEvent] {
        var result: [SessionEvent] = []
        var indices: [String: Int] = [:]
        for event in earlier + later {
            let id = pageEventID(event)
            if let index = indices[id] {
                let existing = result[index]
                if let seq = event.durableSequence, seq == existing.durableSequence {
                    result[index] = SessionEventLogic.preferredDuplicate(existing: existing, incoming: event)
                } else {
                    result[index] = event
                }
            } else {
                indices[id] = result.count
                result.append(event)
            }
        }
        return result
    }

    private static func pageEventID(_ event: SessionEvent) -> String {
        event.voice?.transcriptID ?? event.id
    }

    private static func mergeMessages(_ earlier: [ChatMessage], _ later: [ChatMessage]) -> [ChatMessage] {
        var bySequence: [Int: ChatMessage] = [:]
        for message in earlier + later {
            bySequence[message.seq] = message
        }
        return bySequence.values.sorted { $0.seq < $1.seq }
    }
}

extension SessionMessagesPayload {
    /// Detects older servers that ignore `after_seq` and return a full transcript page
    /// instead of a forward delta, so both Local and Cloud clients cleanly replace history.
    nonisolated func isFullPageIgnoringAfterSeq(
        _ requestedAfterSeq: Int,
        requireWindowMetadata: Bool = false
    ) -> Bool {
        guard requestedAfterSeq > 0 else { return false }
        let hasItems = !(messages ?? []).isEmpty || !(events ?? []).isEmpty
        guard hasItems else { return false }
        if let oldest = oldestSeq, oldest > 0 {
            // Cloud can finalize a reply that started before this event window.
            return oldest <= requestedAfterSeq
        }
        if let minMsg = messages?.map(\.seq).min(), minMsg <= requestedAfterSeq {
            return true
        }
        if requireWindowMetadata && serverHead == nil && replayCursor == nil {
            return true
        }
        return false
    }
}
