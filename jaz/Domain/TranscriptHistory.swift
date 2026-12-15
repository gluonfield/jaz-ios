import Foundation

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
        historyCursor = payload.earlierCursor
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
        if let cursor = payload.replayCursor {
            replayCursor = max(replayCursor ?? 0, cursor)
        }
        historyValidators = payload.historyValidators
        let advancedHead = replayCursor ?? requestedAfterSeq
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
