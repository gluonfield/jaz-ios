import Foundation
import os

private let threadCacheLog = Logger(subsystem: "jaz.ios", category: "SQLiteThreadCache")

/// Builds strictly isolated cache scope identifiers per server mode, origin,
/// workspace/org, and account so switching servers or Cloud accounts never
/// leaks cached threads or bots across boundaries.
nonisolated enum CacheScopeKey {
    struct ServerMatchers: Equatable, Sendable {
        let localScope: String
        let cloudPrefix: String

        func matches(_ scopeKey: String) -> Bool {
            scopeKey == localScope || scopeKey.hasPrefix(cloudPrefix)
        }
    }

    static func make(
        mode: ServerMode,
        baseURL: String,
        orgID: String? = nil,
        orgName: String? = nil,
        userID: String? = nil,
        userEmail: String? = nil
    ) -> String? {
        let normalizedURL = BackendSettings.normalizeBaseURL(baseURL)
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

    static func serverMatchers(for baseURL: String) -> ServerMatchers? {
        let normalized = BackendSettings.normalizeBaseURL(baseURL)
        guard !normalized.isEmpty else {
            return nil
        }
        return ServerMatchers(
            localScope: "local|\(normalized)",
            cloudPrefix: "cloud|\(normalized)|"
        )
    }

    private static func normalizedSegment(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed.replacingOccurrences(of: "|", with: "_")
    }
}

/// Bounds and encodes `ThreadDetail` slices for SQLite persistence so oversized
/// tool outputs or deep histories never bloat disk or slow cold opens.
nonisolated enum ThreadCacheEncoder {
    private static let maxCachedToolTextBytes = 8 * 1024

    static func slice(_ detail: ThreadDetail, limits: LocalCacheDatabase.Limits) -> ThreadDetail {
        var sliced = detail
        let didTrimMessages = limits.maxMessagesPerThread > 0 && sliced.messages.count > limits.maxMessagesPerThread
        let didTrimEvents = limits.maxEventsPerThread > 0 && sliced.events.count > limits.maxEventsPerThread

        if didTrimMessages {
            sliced.messages = Array(sliced.messages.suffix(limits.maxMessagesPerThread))
        }
        if didTrimEvents {
            sliced.events = Array(sliced.events.suffix(limits.maxEventsPerThread))
        }
        if limits.maxActivityPerThread > 0 && sliced.activity.count > limits.maxActivityPerThread {
            sliced.activity = Array(sliced.activity.suffix(limits.maxActivityPerThread))
        }
        if didTrimMessages || didTrimEvents {
            sliced.hasEarlier = true
            updateTrimmedCursor(&sliced, fallback: detail)
        }
        return sliced
    }

    static func encode(_ detail: ThreadDetail, limits: LocalCacheDatabase.Limits) -> (detail: ThreadDetail, data: Data)? {
        let encoder = JSONEncoder()
        var candidate = slice(detail, limits: limits)
        if let raw = try? encoder.encode(candidate), fitsBudget(raw, limits: limits) {
            return (candidate, raw)
        }
        candidate.events = candidate.events.map(compactEvent)
        candidate.acpToolCalls = candidate.acpToolCalls.map(compactToolCall)
        if let raw = try? encoder.encode(candidate), fitsBudget(raw, limits: limits) {
            return (candidate, raw)
        }
        while candidate.messages.count > 16 || candidate.events.count > 32 {
            if candidate.events.count > 32 {
                candidate.events = Array(candidate.events.suffix(max(32, candidate.events.count / 2)))
                candidate.hasEarlier = true
            }
            if candidate.messages.count > 16 {
                candidate.messages = Array(candidate.messages.suffix(max(16, candidate.messages.count / 2)))
                candidate.hasEarlier = true
            }
            updateTrimmedCursor(&candidate, fallback: detail)
            if let raw = try? encoder.encode(candidate), fitsBudget(raw, limits: limits) {
                return (candidate, raw)
            }
        }
        guard let raw = try? encoder.encode(candidate) else {
            return nil
        }
        return (candidate, raw)
    }

    private static func fitsBudget(_ data: Data, limits: LocalCacheDatabase.Limits) -> Bool {
        limits.maxBytesPerThread <= 0 || data.count <= limits.maxBytesPerThread
    }

    private static func updateTrimmedCursor(_ sliced: inout ThreadDetail, fallback: ThreadDetail) {
        let earliestMessageSeq = sliced.messages.first?.seq ?? fallback.historyCursor?.beforeMessageSeq ?? 0
        let earliestEventSeq = sliced.events.compactMap(\.seq).min() ?? fallback.historyCursor?.beforeEventSeq ?? 0
        let earliestSeq = [earliestMessageSeq, earliestEventSeq].filter { $0 > 0 }.min()
        if let revision = sliced.historyRevision {
            sliced.historyCursor = TranscriptHistoryCursor(
                beforeMessageSeq: earliestMessageSeq,
                beforeEventSeq: earliestEventSeq,
                historyRevision: revision,
                beforeSeq: earliestSeq
            )
        }
        sliced.latestPageEventBoundary = max(fallback.latestPageEventBoundary, earliestEventSeq)
    }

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

/// Off-main-thread write coalescer owning all background encoding, streaming
/// event merging, debounce timers, and scope-generation fencing.
private nonisolated final class ThreadCacheWriteCoalescer: @unchecked Sendable {
    private struct TranscriptKey: Hashable {
        let scopeKey: String
        let threadID: String
    }

    private enum PendingPayload {
        case snapshot(ThreadDetail)
        case streaming(base: ThreadDetail, liveEvents: [SessionEvent], cursor: Int?)

        func resolve() -> ThreadDetail? {
            switch self {
            case let .snapshot(detail):
                return detail
            case let .streaming(base, liveEvents, cursor):
                var merged = base
                let numbered = liveEvents.filter { $0.seq != nil }
                guard merged.applyIncrementalEvents(numbered, cursor: cursor) else {
                    return nil
                }
                return merged
            }
        }
    }

    private struct PendingTranscript {
        let payload: PendingPayload
        let generation: Int
    }

    private let database: LocalCacheDatabase
    private let coalesceInterval: TimeInterval
    private let queue = DispatchQueue(label: "jaz.thread-cache.coalescer", qos: .utility)

    private var pendingTranscripts: [TranscriptKey: PendingTranscript] = [:]
    private var pendingWorkItems: [TranscriptKey: DispatchWorkItem] = [:]
    private var scopeGenerations: [String: Int] = [:]
    private var globalGeneration = 0

    init(database: LocalCacheDatabase, coalesceInterval: TimeInterval) {
        self.database = database
        self.coalesceInterval = coalesceInterval
    }

    func enqueueListData(
        _ data: Data,
        scopeKey: String,
        write: @escaping @Sendable (LocalCacheDatabase, String, Data) -> Void
    ) {
        let database = database
        queue.async {
            write(database, scopeKey, data)
        }
    }

    func removeProject(scopeKey: String, projectID: String) {
        let database = database
        queue.async {
            database.deleteProject(scopeKey: scopeKey, projectID: projectID)
        }
    }

    func enqueueSnapshot(_ detail: ThreadDetail, scopeKey: String, threadID: String, coalesced: Bool) {
        enqueueTranscript(.snapshot(detail), scopeKey: scopeKey, threadID: threadID, coalesced: coalesced)
    }

    func enqueueStreaming(base: ThreadDetail, liveEvents: [SessionEvent], cursor: Int?, scopeKey: String, threadID: String) {
        enqueueTranscript(.streaming(base: base, liveEvents: liveEvents, cursor: cursor), scopeKey: scopeKey, threadID: threadID, coalesced: true)
    }

    func removeTranscript(scopeKey: String, threadID: String) {
        let key = TranscriptKey(scopeKey: scopeKey, threadID: threadID)
        queue.async { [weak self] in
            guard let self else {
                return
            }
            self.pendingWorkItems.removeValue(forKey: key)?.cancel()
            self.pendingTranscripts.removeValue(forKey: key)
            self.database.deleteTranscript(scopeKey: scopeKey, threadID: threadID)
        }
    }

    func clearScope(_ scopeKey: String) {
        queue.async { [weak self] in
            guard let self else {
                return
            }
            self.scopeGenerations[scopeKey, default: 0] += 1
            for key in Array(self.pendingTranscripts.keys) where key.scopeKey == scopeKey {
                self.pendingWorkItems.removeValue(forKey: key)?.cancel()
                self.pendingTranscripts.removeValue(forKey: key)
            }
            self.database.deleteScope(scopeKey)
        }
    }

    func purgeServer(_ baseURL: String, matchers: CacheScopeKey.ServerMatchers) {
        queue.async { [weak self] in
            guard let self else {
                return
            }
            self.globalGeneration += 1
            for key in Array(self.pendingTranscripts.keys) where matchers.matches(key.scopeKey) {
                self.pendingWorkItems.removeValue(forKey: key)?.cancel()
                self.pendingTranscripts.removeValue(forKey: key)
            }
            self.database.deleteScopes(matchingServer: baseURL)
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                for key in Array(self.pendingTranscripts.keys) {
                    self.pendingWorkItems.removeValue(forKey: key)?.cancel()
                    self.commitPending(for: key)
                }
                continuation.resume()
            }
        }
        await database.flush()
    }

    private func enqueueTranscript(_ payload: PendingPayload, scopeKey: String, threadID: String, coalesced: Bool) {
        let key = TranscriptKey(scopeKey: scopeKey, threadID: threadID)
        queue.async { [weak self] in
            guard let self else {
                return
            }
            let generation = self.currentGeneration(for: scopeKey)
            self.pendingTranscripts[key] = PendingTranscript(payload: payload, generation: generation)
            self.pendingWorkItems[key]?.cancel()

            if !coalesced || self.coalesceInterval <= 0 {
                self.pendingWorkItems[key] = nil
                self.commitPending(for: key)
                return
            }

            let workItem = DispatchWorkItem { [weak self] in
                self?.commitPending(for: key)
            }
            self.pendingWorkItems[key] = workItem
            self.queue.asyncAfter(deadline: .now() + self.coalesceInterval, execute: workItem)
        }
    }

    private func currentGeneration(for scopeKey: String) -> Int {
        globalGeneration + (scopeGenerations[scopeKey] ?? 0)
    }

    private func commitPending(for key: TranscriptKey) {
        pendingWorkItems[key] = nil
        guard let pending = pendingTranscripts.removeValue(forKey: key),
              currentGeneration(for: key.scopeKey) == pending.generation,
              let resolved = pending.payload.resolve()
        else {
            return
        }
        guard let encoded = ThreadCacheEncoder.encode(resolved, limits: database.limits),
              currentGeneration(for: key.scopeKey) == pending.generation
        else {
            return
        }
        let slice = encoded.detail
        let row = LocalCacheDatabase.TranscriptRow(
            scopeKey: key.scopeKey,
            threadID: key.threadID,
            isBot: slice.session.sourceType == "bot",
            historyRevision: slice.historyRevision,
            latestEventSeq: slice.latestEventSeq,
            replayCursor: slice.replayCursor,
            sessionUpdatedAt: slice.session.updatedAt,
            payload: encoded.data,
            updatedAt: Date().timeIntervalSince1970
        )
        database.writeTranscript(row)
    }
}

/// Persistent SQLite3 WAL implementation of `ThreadCache`.
///
/// - Synchronous reads serve from an in-memory per-scope mirror first, falling
///   back to a sub-millisecond SQLite WAL `query_only` point read on cold miss.
/// - All streaming merges, JSON encoding, and SQLite writes run off the main
///   thread inside `ThreadCacheWriteCoalescer`.
@MainActor
final class SQLiteThreadCache: ThreadCache {
    let database: LocalCacheDatabase
    private let scopeProvider: () -> String?
    private let coalescer: ThreadCacheWriteCoalescer

    private struct ProjectDocumentKey: Hashable {
        let projectID: String
        let kind: ProjectDocumentKind
    }

    private struct ProjectFilesKey: Hashable {
        let projectID: String
        let dirPath: String
    }

    private var activeScope: String?
    private var cachedSessions: [JazSession] = []
    private var cachedArchivedSessions: [JazSession] = []
    private var cachedBots: [Bot] = []
    private var cachedProjects: [JazProject] = []
    private var cachedArchivedProjects: [JazProject] = []
    private var projectDetailsByID: [String: JazProject] = [:]
    private var projectDocumentsByKey: [ProjectDocumentKey: ProjectDocument] = [:]
    private var projectFilesByKey: [ProjectFilesKey: [ProjectFileEntry]] = [:]
    private var projectOverviewsByID: [String: ProjectOverview] = [:]
    private var detailsByID: [String: ThreadDetail] = [:]

    init(
        fileURL: URL,
        scope: @escaping () -> String?,
        limits: LocalCacheDatabase.Limits = .default,
        coalesceInterval: TimeInterval = 0.25
    ) {
        let database = LocalCacheDatabase(fileURL: fileURL, limits: limits)
        self.database = database
        self.scopeProvider = scope
        self.coalescer = ThreadCacheWriteCoalescer(database: database, coalesceInterval: coalesceInterval)
        loadActiveScopeFromDisk()
    }

    // MARK: - ThreadCache

    func sessions() -> [JazSession] {
        syncScopeIfNeeded()
        return cachedSessions
    }

    func setSessions(_ sessions: [JazSession]) {
        syncScopeIfNeeded()
        guard sessions != cachedSessions else {
            return
        }
        cachedSessions = sessions
        persistList(sessions) { db, scope, data in
            db.writeThreadList(scopeKey: scope, kind: "active", payload: data)
        }
    }

    func archivedSessions() -> [JazSession] {
        syncScopeIfNeeded()
        return cachedArchivedSessions
    }

    func setArchivedSessions(_ sessions: [JazSession]) {
        syncScopeIfNeeded()
        guard sessions != cachedArchivedSessions else {
            return
        }
        cachedArchivedSessions = sessions
        persistList(sessions) { db, scope, data in
            db.writeThreadList(scopeKey: scope, kind: "archived", payload: data)
        }
    }

    func bots() -> [Bot] {
        syncScopeIfNeeded()
        return cachedBots
    }

    func setBots(_ bots: [Bot]) {
        syncScopeIfNeeded()
        guard bots != cachedBots else {
            return
        }
        cachedBots = bots
        persistList(bots) { db, scope, data in
            db.writeBotList(scopeKey: scope, payload: data)
        }
    }

    func projects(archived: Bool) -> [JazProject] {
        syncScopeIfNeeded()
        return archived ? cachedArchivedProjects : cachedProjects
    }

    func setProjects(_ projects: [JazProject], archived: Bool) {
        syncScopeIfNeeded()
        if archived {
            guard projects != cachedArchivedProjects else {
                return
            }
            cachedArchivedProjects = projects
            persistList(projects) { db, scope, data in
                db.writeProjectList(scopeKey: scope, kind: "archived", payload: data)
            }
        } else {
            guard projects != cachedProjects else {
                return
            }
            cachedProjects = projects
            persistList(projects) { db, scope, data in
                db.writeProjectList(scopeKey: scope, kind: "active", payload: data)
            }
        }
    }

    func projectDetail(for projectID: String) -> JazProject? {
        syncScopeIfNeeded()
        if let memory = projectDetailsByID[projectID] {
            return memory
        }
        guard let scopeKey = activeScope,
              let data = database.readProjectDetail(scopeKey: scopeKey, projectID: projectID),
              let decoded = try? JSONDecoder().decode(JazProject.self, from: data)
        else {
            return nil
        }
        projectDetailsByID[projectID] = decoded
        return decoded
    }

    func setProjectDetail(_ project: JazProject) {
        syncScopeIfNeeded()
        projectDetailsByID[project.id] = project
        let projectID = project.id
        persistList(project) { db, scope, data in
            db.writeProjectDetail(scopeKey: scope, projectID: projectID, payload: data)
        }
    }

    func projectDocument(projectID: String, kind: ProjectDocumentKind) -> ProjectDocument? {
        syncScopeIfNeeded()
        let key = ProjectDocumentKey(projectID: projectID, kind: kind)
        if let memory = projectDocumentsByKey[key] {
            return memory
        }
        guard let scopeKey = activeScope,
              let data = database.readProjectDocument(scopeKey: scopeKey, projectID: projectID, kind: kind.rawValue),
              let decoded = try? JSONDecoder().decode(ProjectDocument.self, from: data)
        else {
            return nil
        }
        projectDocumentsByKey[key] = decoded
        return decoded
    }

    func setProjectDocument(_ document: ProjectDocument, projectID: String, kind: ProjectDocumentKind) {
        syncScopeIfNeeded()
        let key = ProjectDocumentKey(projectID: projectID, kind: kind)
        projectDocumentsByKey[key] = document
        let rawKind = kind.rawValue
        persistList(document) { db, scope, data in
            db.writeProjectDocument(scopeKey: scope, projectID: projectID, kind: rawKind, payload: data)
        }
    }

    func projectFiles(projectID: String, dirPath: String) -> [ProjectFileEntry]? {
        syncScopeIfNeeded()
        let key = ProjectFilesKey(projectID: projectID, dirPath: dirPath)
        if let memory = projectFilesByKey[key] {
            return memory
        }
        guard let scopeKey = activeScope,
              let data = database.readProjectFiles(scopeKey: scopeKey, projectID: projectID, dirPath: dirPath),
              let decoded = try? JSONDecoder().decode([ProjectFileEntry].self, from: data)
        else {
            return nil
        }
        projectFilesByKey[key] = decoded
        return decoded
    }

    func setProjectFiles(_ entries: [ProjectFileEntry], projectID: String, dirPath: String) {
        syncScopeIfNeeded()
        let key = ProjectFilesKey(projectID: projectID, dirPath: dirPath)
        projectFilesByKey[key] = entries
        persistList(entries) { db, scope, data in
            db.writeProjectFiles(scopeKey: scope, projectID: projectID, dirPath: dirPath, payload: data)
        }
    }

    func projectOverview(for projectID: String) -> ProjectOverview? {
        syncScopeIfNeeded()
        if let memory = projectOverviewsByID[projectID] {
            return memory
        }
        guard let scopeKey = activeScope,
              let data = database.readProjectOverview(scopeKey: scopeKey, projectID: projectID),
              let decoded = try? JSONDecoder().decode(ProjectOverview.self, from: data)
        else {
            return nil
        }
        projectOverviewsByID[projectID] = decoded
        return decoded
    }

    func setProjectOverview(_ overview: ProjectOverview, for projectID: String) {
        syncScopeIfNeeded()
        projectOverviewsByID[projectID] = overview
        persistList(overview) { db, scope, data in
            db.writeProjectOverview(scopeKey: scope, projectID: projectID, payload: data)
        }
    }

    func removeProject(id: String) {
        syncScopeIfNeeded()
        projectDetailsByID.removeValue(forKey: id)
        projectOverviewsByID.removeValue(forKey: id)
        for key in Array(projectDocumentsByKey.keys) where key.projectID == id {
            projectDocumentsByKey.removeValue(forKey: key)
        }
        for key in Array(projectFilesByKey.keys) where key.projectID == id {
            projectFilesByKey.removeValue(forKey: key)
        }
        guard let scopeKey = activeScope else {
            return
        }
        coalescer.removeProject(scopeKey: scopeKey, projectID: id)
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
              let detail = try? JSONDecoder().decode(ThreadDetail.self, from: data)
        else {
            return nil
        }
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
        coalescer.enqueueSnapshot(detail, scopeKey: scopeKey, threadID: sessionID, coalesced: coalesced)
    }

    func persistStreamingEvents(
        _ liveEvents: [SessionEvent],
        cursor: Int?,
        onto base: ThreadDetail,
        for sessionID: String
    ) {
        syncScopeIfNeeded()
        guard let scopeKey = activeScope,
              !liveEvents.isEmpty || cursor != nil
        else {
            return
        }
        coalescer.enqueueStreaming(
            base: base,
            liveEvents: liveEvents,
            cursor: cursor,
            scopeKey: scopeKey,
            threadID: sessionID
        )
    }

    func removeDetail(for sessionID: String) {
        syncScopeIfNeeded()
        detailsByID.removeValue(forKey: sessionID)
        guard let scopeKey = activeScope else {
            return
        }
        coalescer.removeTranscript(scopeKey: scopeKey, threadID: sessionID)
    }

    func switchScope() {
        loadActiveScopeFromDisk()
    }

    func clear() {
        let scopeToClear = activeScope ?? scopeProvider()
        resetInMemory()
        guard let scopeToClear else {
            return
        }
        coalescer.clearScope(scopeToClear)
    }

    func purgeServer(_ baseURL: String) {
        guard let matchers = CacheScopeKey.serverMatchers(for: baseURL) else {
            return
        }
        if let activeScope, matchers.matches(activeScope) {
            resetInMemory()
        }
        coalescer.purgeServer(baseURL, matchers: matchers)
    }

    func flush() async {
        await coalescer.flush()
    }

    // MARK: - Internal Scope Helpers

    private func persistList<T: Encodable>(
        _ items: T,
        write: @escaping @Sendable (LocalCacheDatabase, String, Data) -> Void
    ) {
        guard let scopeKey = activeScope,
              let data = try? JSONEncoder().encode(items)
        else {
            return
        }
        coalescer.enqueueListData(data, scopeKey: scopeKey, write: write)
    }

    private func resetInMemory() {
        cachedSessions = []
        cachedArchivedSessions = []
        cachedBots = []
        cachedProjects = []
        cachedArchivedProjects = []
        projectDetailsByID = [:]
        projectDocumentsByKey = [:]
        projectFilesByKey = [:]
        projectOverviewsByID = [:]
        detailsByID = [:]
    }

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
        projectDetailsByID = [:]
        projectDocumentsByKey = [:]
        projectFilesByKey = [:]
        projectOverviewsByID = [:]
        detailsByID = [:]
        guard let nextScope else {
            cachedSessions = []
            cachedArchivedSessions = []
            cachedBots = []
            cachedProjects = []
            cachedArchivedProjects = []
            return
        }
        let decoder = JSONDecoder()
        cachedSessions = decodeBlob(database.readThreadList(scopeKey: nextScope, kind: "active"), with: decoder) ?? []
        cachedArchivedSessions = decodeBlob(database.readThreadList(scopeKey: nextScope, kind: "archived"), with: decoder) ?? []
        cachedBots = decodeBlob(database.readBotList(scopeKey: nextScope), with: decoder) ?? []
        cachedProjects = decodeBlob(database.readProjectList(scopeKey: nextScope, kind: "active"), with: decoder) ?? []
        cachedArchivedProjects = decodeBlob(database.readProjectList(scopeKey: nextScope, kind: "archived"), with: decoder) ?? []
    }

    private func decodeBlob<T: Decodable>(_ data: Data?, with decoder: JSONDecoder) -> T? {
        guard let data else {
            return nil
        }
        return try? decoder.decode(T.self, from: data)
    }
}
