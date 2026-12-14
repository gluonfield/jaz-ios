import Foundation
import os

private let cacheSyncLog = Logger(subsystem: "jaz.ios", category: "SessionStorePerformance")

/// Bounded LRU cache of pre-built `ChatTimelineEntry` snapshots keyed by
/// session ID so revisiting a thread renders on frame 1 without rebuilding.
@MainActor
struct PreparedTimelineCache {
    private var entries: [String: ChatTimelineEntry] = [:]
    private var order: [String] = []
    private let capacity: Int

    init(capacity: Int = 24) {
        self.capacity = capacity
    }

    func entry(for sessionID: String, matching signature: ChatTimelineSignature) -> ChatTimelineEntry? {
        guard let entry = entries[sessionID],
              entry.signature == signature
        else {
            return nil
        }
        return entry
    }

    mutating func store(_ entry: ChatTimelineEntry, for sessionID: String) {
        entries[sessionID] = entry
        order.removeAll { $0 == sessionID }
        order.append(sessionID)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    mutating func removeAll() {
        entries = [:]
        order = []
    }
}

extension SessionStore {
    private static let maxSynchronousCachedTimelineItems = 200

    /// Switches the in-memory view to the currently active server/workspace/account
    /// cache scope without erasing cached rows belonging to other scopes.
    func reloadForActiveScope() {
        cache.switchScope()
        replaceScopeLists(
            active: cache.sessions(),
            archived: cache.archivedSessions()
        )
    }

    /// Synchronously hydrates a previously cached thread from the persistent WAL
    /// store into memory before the chat view renders frame 1, and pre-warms its
    /// timeline entry when it is a regular chat within synchronous build budget.
    @discardableResult
    func hydrateCachedThread(id: String) -> ThreadDetail? {
        if let existing = details[id] {
            return existing
        }
        guard let cached = cache.detail(for: id) else {
            return nil
        }
        let revision = installDetail(cached, for: id)
        if !cached.session.isBotChat,
           cached.messages.count + cached.events.count <= Self.maxSynchronousCachedTimelineItems {
            let signature = ChatTimelineSignature(
                sessionID: id,
                detailRevision: revision,
                liveEventRevision: 0
            )
            let entry = ChatTimelineCache.buildEntry(
                messages: cached.messages,
                detail: cached,
                liveEvents: [],
                sessionID: id,
                signature: signature
            )
            rememberPreparedTimeline(entry, for: id)
        }
        return cached
    }

    func preparedTimeline(for sessionID: String, matching signature: ChatTimelineSignature) -> ChatTimelineEntry? {
        preparedTimelineCache.entry(for: sessionID, matching: signature)
    }

    func rememberPreparedTimeline(_ entry: ChatTimelineEntry, for sessionID: String) {
        preparedTimelineCache.store(entry, for: sessionID)
    }

    /// Restores a transcript only when it has a checkpoint the server can replay.
    func restoreCheckpointedThread(id: String) -> Int? {
        guard connection.supportsSSECheckpoint,
              let detail = hydrateCachedThread(id: id),
              let replayCursor = detail.replayCursor
        else {
            return nil
        }
        return replayCursor
    }

    /// Background incremental sync for a cached Local thread: fetches only the
    /// lightweight session record (~400 B) and skips the heavy `/messages` page
    /// when the thread is idle and its `updatedAt` + `status` are unchanged.
    /// Live SSE `after_seq` still delivers any newly appended events.
    @discardableResult
    func syncCachedLocalThread(id: String) async -> Bool {
        guard !connection.isCloud,
              let cached = hydrateCachedThread(id: id),
              cached.canWarmSyncLocally,
              let repository = connection.repository
        else {
            return await loadThread(id: id)
        }
        // Discarding a send on Desktop can remove its row without touching the session timestamp.
        if cached.outbox?.isEmpty == false {
            return await loadThread(id: id, force: true)
        }
        do {
            let freshSession = try await repository.session(id: id, refreshing: cached.session)
            guard !Task.isCancelled, connection.repository === repository else {
                return false
            }
            if !showsNewerSnapshot(than: freshSession) {
                applySessionUpdate(freshSession)
            }
            let statusUnchanged = freshSession.status == cached.session.status
            let timestampUnchanged = freshSession.updatedAt == cached.session.updatedAt
            let isIdle = !SessionEventLogic.isACPStateRunning(freshSession.status) && freshSession.status != "running"
            let hasCachedTranscript = !cached.messages.isEmpty || !cached.events.isEmpty
            if statusUnchanged && timestampUnchanged && isIdle && hasCachedTranscript {
                detailErrors[id] = nil
                cacheSyncLog.info(
                    "thread_sync_skipped id=\(id, privacy: .public) latest_event_seq=\(cached.latestEventSeq ?? 0, privacy: .public)"
                )
                return true
            }
        } catch {
            // Legacy servers or minimal test stubs may not expose `GET /v1/sessions/{id}`.
        }
        return await loadThread(id: id)
    }

    /// Loads the thread's latest page. False when it could not be read, and
    /// the thread still shows what it had.
    @discardableResult
    func loadThread(id: String, force: Bool = false) async -> Bool {
        let overallStart = Date()
        let cacheHit: Bool
        if !force {
            cacheHit = hydrateCachedThread(id: id) != nil
        } else {
            cacheHit = details[id] != nil
        }
        await connection.resolveCloudCapabilities()
        guard !Task.isCancelled, let repository = connection.repository else {
            detailErrors[id] = APIError.missingRepository.localizedDescription
            return false
        }
        let load = threadLoads.begin(id)
        let reactionRevision = messageReactions.revision
        let cachedBeforeFetch = details[id]
        do {
            let fetchStart = Date()
            if !force,
               let cached = cachedBeforeFetch,
               cached.canDeltaSync,
               let cursor = cached.deltaSyncCursor,
               let revision = cached.historyRevision {
                return try await syncDeltaThread(
                    id: id,
                    cached: cached,
                    cursor: cursor,
                    revision: revision,
                    load: load,
                    repository: repository,
                    reactionRevision: reactionRevision,
                    cacheHit: cacheHit,
                    fetchStart: fetchStart,
                    overallStart: overallStart
                )
            }

            let fullTag = (cachedBeforeFetch?.etagAfterSeq == nil) ? cachedBeforeFetch?.etag : nil
            let conditional = try await repository.sessionMessagesConditional(id: id, ifNoneMatch: fullTag)
            let fetchMS = elapsedMilliseconds(since: fetchStart)
            switch conditional {
            case .notModified:
                guard try await acceptUnchangedHistory(id, load: load, repository: repository) else { return true }
                detailErrors[id] = nil
                cacheSyncLog.info(
                    "thread_full_304 id=\(id, privacy: .public) fetch_ms=\(fetchMS, privacy: .public)"
                )
                return true
            case let .modified(payload, _):
                return await applyFullLoadedPayload(
                    payload,
                    id: id,
                    load: load,
                    repository: repository,
                    reactionRevision: reactionRevision,
                    cacheHit: cacheHit,
                    fetchMS: fetchMS,
                    overallStart: overallStart
                )
            }
        } catch {
            guard !Task.isCancelled, connection.repository === repository else {
                return false
            }
            detailErrors[id] = error.localizedDescription
            let totalMS = elapsedMilliseconds(since: overallStart)
            cacheSyncLog.error(
                "thread_load_error id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) total_ms=\(totalMS, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    private func syncDeltaThread(
        id: String,
        cached: ThreadDetail,
        cursor: Int,
        revision: Int,
        load: Int,
        repository: any SessionRepository,
        reactionRevision: Int,
        cacheHit: Bool,
        fetchStart: Date,
        overallStart: Date
    ) async throws -> Bool {
        let deltaTag = cached.historyValidators?.metadataETag ?? (cached.etagAfterSeq == cursor ? cached.etag : nil)
        let outcome = try await repository.sessionMessagesDelta(
            id: id,
            afterSeq: cursor,
            historyRevision: revision,
            historyView: cached.historyValidators?.historyView,
            ifNoneMatch: deltaTag
        )
        guard !Task.isCancelled, connection.repository === repository else {
            return false
        }
        let fetchMS = elapsedMilliseconds(since: fetchStart)
        switch outcome {
        case let .notModified(newTag):
            guard try await acceptUnchangedHistory(id, load: load, repository: repository) else { return true }
            if let newTag, var current = details[id], current.etag != newTag || current.etagAfterSeq != cursor {
                current.etag = newTag
                current.etagAfterSeq = cursor
                setDetail(current, for: id, coalesced: true)
            }
            detailErrors[id] = nil
            cacheSyncLog.info(
                "thread_delta_304 id=\(id, privacy: .public) after_seq=\(cursor, privacy: .public) fetch_ms=\(fetchMS, privacy: .public)"
            )
            return true
        case let .delta(payload):
            guard threadLoads.isNewest(load, of: id) else {
                return true
            }
            var merged = details[id] ?? cached
            merged.applyDeltaPayload(payload, requestedAfterSeq: cursor)
            merged.session = keepingNewerQueue(merged.session)
            if !(payload.messages ?? []).isEmpty || !(payload.events ?? []).isEmpty {
                messageReactions.acceptSnapshot(payload, through: reactionRevision)
                for event in payload.events ?? [] where event.messageID != nil && event.reactions != nil {
                    messageReactions.apply(event, threadID: id)
                }
            }
            setDetail(merged, for: id, coalesced: false)
            detailErrors[id] = nil
            upsertSession(merged.session)
            cacheSyncLog.info(
                "thread_delta_applied id=\(id, privacy: .public) after_seq=\(cursor, privacy: .public) fetch_ms=\(fetchMS, privacy: .public) delta_messages=\((payload.messages ?? []).count, privacy: .public) delta_events=\((payload.events ?? []).count, privacy: .public)"
            )
            return true
        case let .full(payload):
            return await applyFullLoadedPayload(
                payload,
                id: id,
                load: load,
                repository: repository,
                reactionRevision: reactionRevision,
                cacheHit: cacheHit,
                fetchMS: fetchMS,
                overallStart: overallStart
            )
        case .conflict:
            cacheSyncLog.info(
                "thread_delta_conflict_resync id=\(id, privacy: .public) after_seq=\(cursor, privacy: .public) revision=\(revision, privacy: .public)"
            )
            let fullPayload = try await repository.sessionMessages(id: id)
            let totalFetchMS = elapsedMilliseconds(since: fetchStart)
            return await applyFullLoadedPayload(
                fullPayload,
                id: id,
                load: load,
                repository: repository,
                reactionRevision: reactionRevision,
                cacheHit: cacheHit,
                fetchMS: totalFetchMS,
                overallStart: overallStart
            )
        }
    }

    private func applyFullLoadedPayload(
        _ payload: SessionMessagesPayload,
        id: String,
        load: Int,
        repository: any SessionRepository,
        reactionRevision: Int,
        cacheHit: Bool,
        fetchMS: Int,
        overallStart: Date
    ) async -> Bool {
        let detailStart = Date()
        var detail = await Task.detached(priority: .userInitiated) {
            ThreadDetail(payload: payload)
        }.value
        guard !Task.isCancelled, connection.repository === repository else {
            return false
        }
        // A later load already answered: the thread shows newer messages.
        guard threadLoads.isNewest(load, of: id) else {
            return true
        }
        var revisionResync = false
        if let previous = details[id] {
            if detail.hasRevisionMismatch(with: previous) {
                revisionResync = true
            } else {
                detail.preserveHistory(from: previous)
            }
        }
        // A load that started before a queue change can finish after it.
        detail.session = keepingNewerQueue(detail.session)
        let detailMS = elapsedMilliseconds(since: detailStart)
        let applyStart = Date()
        messageReactions.acceptSnapshot(payload, through: reactionRevision)
        setDetail(detail, for: id, coalesced: false)
        detailErrors[id] = nil
        upsertSession(detail.session)
        let applyMS = elapsedMilliseconds(since: applyStart)
        let totalMS = elapsedMilliseconds(since: overallStart)
        cacheSyncLog.info(
            "thread_load id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) revision_resync=\(revisionResync, privacy: .public) fetch_ms=\(fetchMS, privacy: .public) detail_ms=\(detailMS, privacy: .public) apply_ms=\(applyMS, privacy: .public) total_ms=\(totalMS, privacy: .public) messages=\(detail.messages.count, privacy: .public) events=\(detail.events.count, privacy: .public) activity=\(detail.activity.count, privacy: .public)"
        )
        return true
    }

    private func acceptUnchangedHistory(_ id: String, load: Int, repository: any SessionRepository) async throws -> Bool {
        let before = queueSession(id)
        let queue = connection.isCloud || before?.isBotChat == true ? nil : try await repository.loadQueue(id: id)
        guard !Task.isCancelled, connection.repository === repository else { throw CancellationError() }
        guard threadLoads.isNewest(load, of: id) else { return false }
        if let queue, before == queueSession(id), before?.queueRevision != queue.revision {
            updateQueue(id) { $0.apply(queue) }
        }
        return true
    }

    func queueSession(_ sessionID: String) -> JazSession? {
        details[sessionID]?.session ?? sessions.first { $0.id == sessionID }
    }

    /// Whether the thread shows a server snapshot newer than `snapshot`. One
    /// stamped earlier was read before it, so its queue is out of date.
    func showsNewerSnapshot(than snapshot: JazSession) -> Bool {
        guard let shown = queueSession(snapshot.id).flatMap({ ISODate.parse($0.updatedAt) }),
              let read = ISODate.parse(snapshot.updatedAt)
        else {
            return false
        }
        return shown > read
    }

    /// `snapshot`, keeping the queue the thread shows from a newer one.
    func keepingNewerQueue(_ snapshot: JazSession) -> JazSession {
        guard showsNewerSnapshot(than: snapshot), let shown = queueSession(snapshot.id) else {
            return snapshot
        }
        var session = snapshot
        session.copyQueue(from: shown)
        session.updatedAt = shown.updatedAt
        return session
    }

    func mergeLiveEvent(_ event: SessionEvent, for sessionID: String) {
        guard var detail = details[sessionID] else {
            return
        }
        if detail.applyIncrementalEvents([event], cursor: event.seq) {
            setDetail(detail, for: sessionID, coalesced: true)
        }
    }

    /// Applies incremental SSE events into the stored detail (for example when
    /// closing a thread stream) so subsequent opens show them on frame 1 and
    /// resume SSE from the latest sequence.
    func applyIncrementalEvents(
        _ incoming: [SessionEvent],
        for sessionID: String,
        cursor: Int? = nil,
        coalesced: Bool = false
    ) {
        guard !incoming.isEmpty || cursor != nil,
              var detail = details[sessionID]
        else {
            return
        }
        guard detail.applyIncrementalEvents(incoming, cursor: cursor) else {
            return
        }
        setDetail(detail, for: sessionID, coalesced: coalesced)
    }

    /// Persists an incremental streaming snapshot to SQLite off the main thread
    /// (O(1) on MainActor; merging, slicing, and JSON encoding run on the
    /// background coalescer when the debounce timer fires).
    func persistStreamingSnapshot(for sessionID: String, liveEvents: [SessionEvent], cursor: Int? = nil) {
        guard let base = details[sessionID],
              !liveEvents.isEmpty || cursor != nil
        else {
            return
        }
        cache.persistStreamingEvents(liveEvents, cursor: cursor, onto: base, for: sessionID)
    }
}

private func elapsedMilliseconds(since start: Date) -> Int {
    max(0, Int(Date().timeIntervalSince(start) * 1_000))
}
