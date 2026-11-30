import Foundation
import os

private let threadCacheLog = Logger(subsystem: "jaz.ios", category: "SQLiteThreadCache")

/// Builds strictly isolated cache scope identifiers per server mode, origin,
/// workspace/org, and account so switching servers or Cloud accounts never
/// leaks cached threads or bots across boundaries.
nonisolated enum CacheScopeKey {
    static func make(
        mode: ServerMode,
        baseURL: String,
        orgID: String? = nil,
        orgName: String? = nil,
        userID: String? = nil,
        userEmail: String? = nil
    ) -> String? {
        let normalizedURL = normalizeBaseURL(baseURL)
        guard !normalizedURL.isEmpty else {
            return nil
        }
        switch mode {
        case .local:
            return "local|\(normalizedURL)"
        case .cloud:
            let org = normalizedSegment(orgID) ?? normalizedSegment(orgName) ?? "_"
            let account = normalizedSegment(userID) ?? normalizedSegment(userEmail) ?? "_"
            return "cloud|\(normalizedURL)|\(org)|\(account)"
        }
    }

    private static func normalizedSegment(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed.replacingOccurrences(of: "|", with: "_")
    }

    private static func normalizeBaseURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }
        var value = trimmed
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://" + value
        }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return trimmed
        }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = components.port
        return origin.string ?? trimmed
    }
}

/// Serializable recent transcript slice persisted in SQLite.
nonisolated struct CachedThreadTranscript: Codable, Sendable {
    var session: JazSession
    var messages: [ChatMessage]
    var events: [SessionEvent]
    var activity: [ActivityEntry]
    var acpState: String?
    var acpActiveOperation: String?
    var acpAssistant: String?
    var acpThought: String?
    var acpModes: ACPModeState?
    var acpPlan: [PlanEntry]
    var acpToolCalls: [ACPToolCall]
    var acpPermissions: [ACPPermission]
    var acpError: String?
    var acpChildren: [ACPJobSnapshot]
    var hasEarlier: Bool
    var historyCursor: TranscriptHistoryCursor?
    var historyRevision: Int?
    var latestEventSeq: Int?
    var serverHead: Int?
    var replayCursor: Int?
    var latestPageEventBoundary: Int

    init(detail: ThreadDetail, limits: LocalCacheDatabase.Limits) {
        let trimmedMessages: [ChatMessage]
        let trimmedEvents: [SessionEvent]
        let trimmedActivity: [ActivityEntry]
        let didTrimMessages = limits.maxMessagesPerThread > 0 && detail.messages.count > limits.maxMessagesPerThread
        let didTrimEvents = limits.maxEventsPerThread > 0 && detail.events.count > limits.maxEventsPerThread

        if didTrimMessages {
            trimmedMessages = Array(detail.messages.suffix(limits.maxMessagesPerThread))
        } else {
            trimmedMessages = detail.messages
        }
        if didTrimEvents {
            trimmedEvents = Array(detail.events.suffix(limits.maxEventsPerThread))
        } else {
            trimmedEvents = detail.events
        }
        if limits.maxActivityPerThread > 0 && detail.activity.count > limits.maxActivityPerThread {
            trimmedActivity = Array(detail.activity.suffix(limits.maxActivityPerThread))
        } else {
            trimmedActivity = detail.activity
        }

        session = detail.session
        messages = trimmedMessages
        events = trimmedEvents
        activity = trimmedActivity
        acpState = detail.acpState
        acpActiveOperation = detail.acpActiveOperation
        acpAssistant = detail.acpAssistant
        acpThought = detail.acpThought
        acpModes = detail.acpModes
        acpPlan = detail.acpPlan
        acpToolCalls = detail.acpToolCalls
        acpPermissions = detail.acpPermissions
        acpError = detail.acpError
        acpChildren = detail.acpChildren
        historyRevision = detail.historyRevision
        latestEventSeq = detail.latestEventSeq
        serverHead = detail.serverHead
        replayCursor = detail.replayCursor

        if didTrimMessages || didTrimEvents {
            hasEarlier = true
            let earliestMessageSeq = trimmedMessages.first?.seq ?? detail.historyCursor?.beforeMessageSeq ?? 0
            let earliestEventSeq = trimmedEvents.compactMap(\.seq).min() ?? detail.historyCursor?.beforeEventSeq ?? 0
            let earliestSeq = [earliestMessageSeq, earliestEventSeq].filter { $0 > 0 }.min()
            if let revision = detail.historyRevision {
                historyCursor = TranscriptHistoryCursor(
                    beforeMessageSeq: earliestMessageSeq,
                    beforeEventSeq: earliestEventSeq,
                    historyRevision: revision,
                    beforeSeq: earliestSeq
                )
            } else {
                historyCursor = detail.historyCursor
            }
            latestPageEventBoundary = max(detail.latestPageEventBoundary, earliestEventSeq)
        } else {
            hasEarlier = detail.hasEarlier
            historyCursor = detail.historyCursor
            latestPageEventBoundary = detail.latestPageEventBoundary
        }
    }

    func toThreadDetail() -> ThreadDetail {
        ThreadDetail(
            session: session,
            messages: messages,
            events: events,
            activity: activity,
            acpState: acpState,
            acpActiveOperation: acpActiveOperation,
            acpAssistant: acpAssistant,
            acpThought: acpThought,
            acpModes: acpModes,
            acpPlan: acpPlan,
            acpToolCalls: acpToolCalls,
            acpPermissions: acpPermissions,
            acpError: acpError,
            acpChildren: acpChildren,
            hasEarlier: hasEarlier,
            historyCursor: historyCursor,
            historyRevision: historyRevision,
            latestEventSeq: latestEventSeq,
            serverHead: serverHead,
            replayCursor: replayCursor,
            latestPageEventBoundary: latestPageEventBoundary
        )
    }

    /// Encodes a bounded transcript payload, compacting oversized tool output blobs
    /// if a single thread would otherwise exceed `limits.maxBytesPerThread`.
    func encoded(limits: LocalCacheDatabase.Limits) -> Data? {
        let encoder = JSONEncoder()
        if let raw = try? encoder.encode(self),
           limits.maxBytesPerThread <= 0 || raw.count <= limits.maxBytesPerThread {
            return raw
        }
        var compacted = self
        compacted.events = compacted.events.map(Self.compactEvent)
        compacted.acpToolCalls = compacted.acpToolCalls.map(Self.compactToolCall)
        if let raw = try? encoder.encode(compacted),
           limits.maxBytesPerThread <= 0 || raw.count <= limits.maxBytesPerThread {
            return raw
        }
        // Final fallback: keep the most recent tail slice so the row fits within budget.
        while compacted.messages.count > 16 || compacted.events.count > 32 {
            if compacted.events.count > 32 {
                compacted.events = Array(compacted.events.suffix(max(32, compacted.events.count / 2)))
                compacted.hasEarlier = true
            }
            if compacted.messages.count > 16 {
                compacted.messages = Array(compacted.messages.suffix(max(16, compacted.messages.count / 2)))
                compacted.hasEarlier = true
            }
            if let revision = compacted.historyRevision {
                let firstMsg = compacted.messages.first?.seq ?? 0
                let firstEvent = compacted.events.compactMap(\.seq).min() ?? 0
                let oldest = [firstMsg, firstEvent].filter { $0 > 0 }.min()
                compacted.historyCursor = TranscriptHistoryCursor(
                    beforeMessageSeq: firstMsg,
                    beforeEventSeq: firstEvent,
                    historyRevision: revision,
                    beforeSeq: oldest
                )
            }
            if let raw = try? encoder.encode(compacted),
               limits.maxBytesPerThread <= 0 || raw.count <= limits.maxBytesPerThread {
                return raw
            }
        }
        return try? encoder.encode(compacted)
    }

    private static let maxCachedToolTextBytes = 8 * 1024

    private static func compactEvent(_ event: SessionEvent) -> SessionEvent {
        guard var acp = event.acp, let calls = acp.toolCalls, !calls.isEmpty else {
            return event
        }
        acp.toolCalls = calls.map(compactToolCall)
        var copy = event
        copy.acp = acp
        return copy
    }

    private static func compactToolCall(_ call: ACPToolCall) -> ACPToolCall {
        var copy = call
        if let content = copy.content {
            copy.content = content.map { item in
                var next = item
                if let text = next.text, text.utf8.count > maxCachedToolTextBytes {
                    next.text = String(text.prefix(maxCachedToolTextBytes))
                }
                if let oldText = next.oldText, oldText.utf8.count > maxCachedToolTextBytes {
                    next.oldText = String(oldText.prefix(maxCachedToolTextBytes))
                }
                if let newText = next.newText, newText.utf8.count > maxCachedToolTextBytes {
                    next.newText = String(newText.prefix(maxCachedToolTextBytes))
                }
                return next
            }
        }
        if var runtime = copy.runtime,
           let output = runtime.terminalOutput,
           output.utf8.count > maxCachedToolTextBytes {
            runtime.terminalOutput = String(output.suffix(maxCachedToolTextBytes))
            copy.runtime = runtime
        }
        if let rawOutput = copy.rawOutput,
           case let .string(text) = rawOutput,
           text.utf8.count > maxCachedToolTextBytes {
            copy.rawOutput = .string(String(text.prefix(maxCachedToolTextBytes)))
        }
        return copy
    }
}

/// Persistent SQLite3 WAL implementation of `ThreadCache`.
///
/// - Synchronous reads serve from an in-memory per-scope cache first, falling
///   back to a sub-millisecond SQLite WAL `query_only` point read on cold miss.
/// - All JSON encoding and SQLite writes run off the main thread on a coalescing
///   background queue so rapid streaming deltas never stall the UI.
final class SQLiteThreadCache: ThreadCache {
    private struct TranscriptKey: Hashable, Sendable {
        var scopeKey: String
        var threadID: String
    }

    private struct PendingTranscript: Sendable {
        var detail: ThreadDetail
        var generation: Int
    }

    let database: LocalCacheDatabase
    private let scopeProvider: () -> String?
    private let coalesceInterval: TimeInterval
    private let coalescerQueue = DispatchQueue(label: "jaz.thread-cache.coalescer", qos: .utility)

    private var activeScope: String?
    private var cachedSessions: [JazSession] = []
    private var cachedArchivedSessions: [JazSession] = []
    private var cachedBots: [Bot] = []
    private var detailsByID: [String: ThreadDetail] = [:]

    private var pendingTranscripts: [TranscriptKey: PendingTranscript] = [:]
    private var pendingWorkItems: [TranscriptKey: DispatchWorkItem] = [:]
    private var scopeGenerations: [String: Int] = [:]
    private var globalGeneration = 0

    init(
        fileURL: URL,
        scope: @escaping () -> String?,
        limits: LocalCacheDatabase.Limits = .default,
        coalesceInterval: TimeInterval = 0.25
    ) {
        self.database = LocalCacheDatabase(fileURL: fileURL, limits: limits)
        self.scopeProvider = scope
        self.coalesceInterval = coalesceInterval
        loadActiveScopeFromDisk()
    }

    // MARK: - ThreadCache

    func sessions() -> [JazSession] {
        syncScopeIfNeeded()
        return cachedSessions
    }

    func setSessions(_ sessions: [JazSession]) {
        syncScopeIfNeeded()
        guard let scopeKey = activeScope else {
            cachedSessions = sessions
            return
        }
        guard sessions != cachedSessions else {
            return
        }
        cachedSessions = sessions
        let database = database
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            let generation = self.currentGeneration(for: scopeKey)
            guard let data = try? JSONEncoder().encode(sessions),
                  self.currentGeneration(for: scopeKey) == generation
            else {
                return
            }
            database.writeThreadList(scopeKey: scopeKey, kind: "active", payload: data)
        }
    }

    func archivedSessions() -> [JazSession] {
        syncScopeIfNeeded()
        return cachedArchivedSessions
    }

    func setArchivedSessions(_ sessions: [JazSession]) {
        syncScopeIfNeeded()
        guard let scopeKey = activeScope else {
            cachedArchivedSessions = sessions
            return
        }
        guard sessions != cachedArchivedSessions else {
            return
        }
        cachedArchivedSessions = sessions
        let database = database
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            let generation = self.currentGeneration(for: scopeKey)
            guard let data = try? JSONEncoder().encode(sessions),
                  self.currentGeneration(for: scopeKey) == generation
            else {
                return
            }
            database.writeThreadList(scopeKey: scopeKey, kind: "archived", payload: data)
        }
    }

    func bots() -> [Bot] {
        syncScopeIfNeeded()
        return cachedBots
    }

    func setBots(_ bots: [Bot]) {
        syncScopeIfNeeded()
        guard let scopeKey = activeScope else {
            cachedBots = bots
            return
        }
        guard bots != cachedBots else {
            return
        }
        cachedBots = bots
        let database = database
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            let generation = self.currentGeneration(for: scopeKey)
            guard let data = try? JSONEncoder().encode(bots),
                  self.currentGeneration(for: scopeKey) == generation
            else {
                return
            }
            database.writeBotList(scopeKey: scopeKey, payload: data)
        }
    }

    func detail(for sessionID: String) -> ThreadDetail? {
        syncScopeIfNeeded()
        if let memory = detailsByID[sessionID] {
            return memory
        }
        guard let scopeKey = activeScope else {
            return nil
        }
        let readStart = ContinuousClock.now
        guard let data = database.readTranscript(scopeKey: scopeKey, threadID: sessionID),
              let cached = try? JSONDecoder().decode(CachedThreadTranscript.self, from: data)
        else {
            return nil
        }
        let detail = cached.toThreadDetail()
        detailsByID[sessionID] = detail
        let elapsed = readStart.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
        threadCacheLog.info(
            "sqlite_cache_hit id=\(sessionID, privacy: .public) bytes=\(data.count, privacy: .public) read_ms=\(String(format: "%.2f", ms), privacy: .public)"
        )
        return detail
    }

    func setDetail(_ detail: ThreadDetail, for sessionID: String) {
        setDetail(detail, for: sessionID, coalesced: false)
    }

    func setDetail(_ detail: ThreadDetail, for sessionID: String, coalesced: Bool) {
        syncScopeIfNeeded()
        detailsByID[sessionID] = detail
        guard let scopeKey = activeScope else {
            return
        }
        let key = TranscriptKey(scopeKey: scopeKey, threadID: sessionID)
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            let generation = self.currentGeneration(for: scopeKey)
            self.pendingTranscripts[key] = PendingTranscript(detail: detail, generation: generation)
            self.pendingWorkItems[key]?.cancel()

            if !coalesced || self.coalesceInterval <= 0 {
                self.pendingWorkItems[key] = nil
                self.commitPendingTranscriptOnCoalescerQueue(for: key)
                return
            }

            let workItem = DispatchWorkItem { [weak self] in
                self?.commitPendingTranscriptOnCoalescerQueue(for: key)
            }
            self.pendingWorkItems[key] = workItem
            self.coalescerQueue.asyncAfter(deadline: .now() + self.coalesceInterval, execute: workItem)
        }
    }

    func removeDetail(for sessionID: String) {
        syncScopeIfNeeded()
        detailsByID.removeValue(forKey: sessionID)
        guard let scopeKey = activeScope else {
            return
        }
        let key = TranscriptKey(scopeKey: scopeKey, threadID: sessionID)
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.pendingWorkItems.removeValue(forKey: key)?.cancel()
            self.pendingTranscripts.removeValue(forKey: key)
            self.database.deleteTranscript(scopeKey: scopeKey, threadID: sessionID)
        }
    }

    func switchScope() {
        loadActiveScopeFromDisk()
    }

    func clear() {
        let scopeToClear = activeScope ?? scopeProvider()
        cachedSessions = []
        cachedArchivedSessions = []
        cachedBots = []
        detailsByID = [:]
        guard let scopeToClear else {
            return
        }
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.bumpGeneration(for: scopeToClear)
            self.cancelPending(matchingScope: scopeToClear)
            self.database.deleteScope(scopeToClear)
        }
    }

    func purgeServer(_ baseURL: String) {
        let normalized = BackendSettings.normalizeBaseURL(baseURL)
        guard !normalized.isEmpty else {
            return
        }
        let localScope = "local|\(normalized)"
        let cloudPrefix = "cloud|\(normalized)|"
        if let activeScope,
           activeScope == localScope || activeScope.hasPrefix(cloudPrefix) {
            cachedSessions = []
            cachedArchivedSessions = []
            cachedBots = []
            detailsByID = [:]
        }
        coalescerQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.globalGeneration += 1
            for key in Array(self.pendingTranscripts.keys)
            where key.scopeKey == localScope || key.scopeKey.hasPrefix(cloudPrefix) {
                self.pendingWorkItems.removeValue(forKey: key)?.cancel()
                self.pendingTranscripts.removeValue(forKey: key)
            }
            self.database.deleteScopes(matchingServer: normalized)
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            coalescerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                let keys = Array(self.pendingTranscripts.keys)
                for key in keys {
                    self.pendingWorkItems.removeValue(forKey: key)?.cancel()
                    self.commitPendingTranscriptOnCoalescerQueue(for: key)
                }
                continuation.resume()
            }
        }
        await database.flush()
    }

    // MARK: - Internal Scope & Coalescing Helpers

    private func syncScopeIfNeeded() {
        let current = scopeProvider()
        guard current != activeScope else {
            return
        }
        loadActiveScopeFromDisk()
    }

    private func loadActiveScopeFromDisk() {
        let nextScope = scopeProvider()
        activeScope = nextScope
        detailsByID = [:]
        guard let nextScope else {
            cachedSessions = []
            cachedArchivedSessions = []
            cachedBots = []
            return
        }
        let decoder = JSONDecoder()
        if let data = database.readThreadList(scopeKey: nextScope, kind: "active"),
           let decoded = try? decoder.decode([JazSession].self, from: data) {
            cachedSessions = decoded
        } else {
            cachedSessions = []
        }
        if let data = database.readThreadList(scopeKey: nextScope, kind: "archived"),
           let decoded = try? decoder.decode([JazSession].self, from: data) {
            cachedArchivedSessions = decoded
        } else {
            cachedArchivedSessions = []
        }
        if let data = database.readBotList(scopeKey: nextScope),
           let decoded = try? decoder.decode([Bot].self, from: data) {
            cachedBots = decoded
        } else {
            cachedBots = []
        }
    }

    private func currentGeneration(for scopeKey: String) -> Int {
        globalGeneration + (scopeGenerations[scopeKey] ?? 0)
    }

    private func bumpGeneration(for scopeKey: String) {
        scopeGenerations[scopeKey, default: 0] += 1
    }

    private func cancelPending(matchingScope scopeKey: String) {
        for key in Array(pendingTranscripts.keys) where key.scopeKey == scopeKey {
            pendingWorkItems.removeValue(forKey: key)?.cancel()
            pendingTranscripts.removeValue(forKey: key)
        }
    }

    private func commitPendingTranscriptOnCoalescerQueue(for key: TranscriptKey) {
        pendingWorkItems[key] = nil
        guard let pending = pendingTranscripts.removeValue(forKey: key),
              currentGeneration(for: key.scopeKey) == pending.generation
        else {
            return
        }
        let limits = database.limits
        let slice = CachedThreadTranscript(detail: pending.detail, limits: limits)
        guard let payload = slice.encoded(limits: limits),
              currentGeneration(for: key.scopeKey) == pending.generation
        else {
            return
        }
        let row = LocalCacheDatabase.TranscriptRow(
            scopeKey: key.scopeKey,
            threadID: key.threadID,
            isBot: slice.session.sourceType == "bot",
            historyRevision: slice.historyRevision,
            latestEventSeq: slice.latestEventSeq,
            serverHead: slice.serverHead,
            replayCursor: slice.replayCursor,
            latestPageEventBoundary: slice.latestPageEventBoundary,
            hasEarlier: slice.hasEarlier,
            beforeMessageSeq: slice.historyCursor?.beforeMessageSeq,
            beforeEventSeq: slice.historyCursor?.beforeEventSeq,
            beforeSeq: slice.historyCursor?.beforeSeq,
            sessionUpdatedAt: slice.session.updatedAt,
            payload: payload,
            updatedAt: Date().timeIntervalSince1970
        )
        database.writeTranscript(row)
    }
}
