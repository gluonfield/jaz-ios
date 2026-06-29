import Foundation
import Observation
import os

private let sessionStorePerformanceLog = Logger(subsystem: "jaz.ios", category: "SessionStorePerformance")

@MainActor
@Observable
final class SessionStore {
    private let connection: ConnectionStore
    private let cache: any ThreadCache

    private(set) var sessions: [JazSession] = []
    private(set) var sessionItems: [SessionListItem] = []
    private(set) var archivedSessions: [JazSession] = []
    private(set) var archivedSessionItems: [SessionListItem] = []
    private(set) var feedItems: [FeedItem] = []
    private(set) var details: [String: ThreadDetail] = [:]
    private(set) var detailRevisions: [String: Int] = [:]
    private(set) var agentSettings: AgentSettings?
    private(set) var projects: [Project] = []
    private(set) var filesystemDirs: [String: FilesystemDirs] = [:]

    private(set) var threadSearchResults: [ThreadSearchResult] = []
    private(set) var isSearchingThreads = false
    var threadSearchError: String?

    var isLoadingSessions = false
    var isLoadingArchivedSessions = false
    var isLoadingFeed = false
    var isLoadingMetadata = false
    var loadingFilesystemDirs: Set<String> = []
    var sessionsError: String?
    var archivedSessionsError: String?
    var feedError: String?
    var metadataError: String?
    var detailErrors: [String: String] = [:]
    var filesystemDirErrors: [String: String] = [:]
    private var sessionsRefreshInFlight = false
    private var feedRefreshInFlight = false

    init(connection: ConnectionStore, cache: any ThreadCache) {
        self.connection = connection
        self.cache = cache
        sessions = cache.sessions()
        sessionItems = SessionGrouping.groupForDisplay(sessions)
    }

    func reset() {
        cache.clear()
        sessions = []
        sessionItems = []
        archivedSessions = []
        archivedSessionItems = []
        feedItems = []
        details = [:]
        detailRevisions = [:]
        agentSettings = nil
        projects = []
        filesystemDirs = [:]
        isLoadingSessions = false
        isLoadingArchivedSessions = false
        isLoadingFeed = false
        isLoadingMetadata = false
        loadingFilesystemDirs = []
        sessionsError = nil
        archivedSessionsError = nil
        feedError = nil
        metadataError = nil
        detailErrors = [:]
        filesystemDirErrors = [:]
        sessionsRefreshInFlight = false
        feedRefreshInFlight = false
    }

    func refreshSessions() async {
        guard let repository = connection.repository else {
            sessionsError = APIError.missingRepository.localizedDescription
            return
        }
        guard !sessionsRefreshInFlight else { return }
        sessionsRefreshInFlight = true
        isLoadingSessions = true
        sessionsError = nil
        defer {
            isLoadingSessions = false
            sessionsRefreshInFlight = false
        }
        do {
            let loaded = try await repository.listSessions()
            setSessions(loaded)
        } catch {
            sessionsError = error.localizedDescription
        }
    }

    func pollSessionsUntilCancelled() async {
        while !Task.isCancelled {
            let delay = sessions.contains(where: isFreshlyRunning) ? 3.0 : 15.0
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await refreshSessionsSilently()
        }
    }

    func pollFeedUntilCancelled() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await refreshFeedSilently()
        }
    }

    func refreshFeed() async {
        guard let repository = connection.repository else {
            feedError = APIError.missingRepository.localizedDescription
            return
        }
        guard !feedRefreshInFlight else { return }
        feedRefreshInFlight = true
        isLoadingFeed = true
        feedError = nil
        defer {
            isLoadingFeed = false
            feedRefreshInFlight = false
        }
        do {
            feedItems = try await repository.listFeed()
        } catch {
            feedError = error.localizedDescription
        }
    }

    func searchThreads(query: String, includeArchived: Bool = true, limit: Int = 30) async {
        guard let repository = connection.repository else {
            threadSearchError = APIError.missingRepository.localizedDescription
            return
        }
        isSearchingThreads = true
        threadSearchError = nil
        defer { isSearchingThreads = false }
        do {
            threadSearchResults = try await repository.searchSessions(
                query: query,
                limit: limit,
                includeArchived: includeArchived
            )
        } catch is CancellationError {
            // A newer query superseded this one; leave prior results in place.
        } catch {
            threadSearchError = error.localizedDescription
        }
    }

    func clearThreadSearch() {
        threadSearchResults = []
        threadSearchError = nil
        isSearchingThreads = false
    }

    func loadArchivedSessions() async {
        guard let repository = connection.repository else {
            archivedSessionsError = APIError.missingRepository.localizedDescription
            return
        }
        isLoadingArchivedSessions = true
        archivedSessionsError = nil
        do {
            let loaded = try await repository.listArchivedSessions()
            setArchivedSessions(loaded)
        } catch {
            archivedSessionsError = error.localizedDescription
        }
        isLoadingArchivedSessions = false
    }

    func loadMetadata() async {
        guard let repository = connection.repository else {
            metadataError = APIError.missingRepository.localizedDescription
            return
        }
        isLoadingMetadata = true
        metadataError = nil
        async let settingsLoad = repository.agentSettings()
        async let projectsLoad = repository.projects()
        do {
            let (settings, loadedProjects) = try await (settingsLoad, projectsLoad)
            agentSettings = settings
            projects = loadedProjects
        } catch {
            metadataError = error.localizedDescription
        }
        isLoadingMetadata = false
    }

    func loadFilesystemDirs(path: String, force: Bool = false) async {
        guard let repository = connection.repository else {
            filesystemDirErrors[path] = APIError.missingRepository.localizedDescription
            return
        }
        let key = path.trimmed
        guard force || filesystemDirs[key] == nil else { return }
        guard !loadingFilesystemDirs.contains(key) else { return }

        loadingFilesystemDirs.insert(key)
        defer { loadingFilesystemDirs.remove(key) }
        filesystemDirErrors[key] = nil
        do {
            let response = try await repository.filesystemDirs(path: key)
            filesystemDirs[key] = response
            filesystemDirs[response.path] = response
        } catch {
            filesystemDirErrors[key] = error.localizedDescription
        }
    }

    func addProject(path: String) async throws -> Project {
        guard let repository = connection.repository else { throw APIError.missingRepository }
        let project = try await repository.addProject(path: path)
        do {
            projects = try await repository.projects()
        } catch {
            upsertProject(project)
        }
        return project
    }

    func loadThread(id: String, force: Bool = false) async {
        let overallStart = Date()
        guard let repository = connection.repository else {
            detailErrors[id] = APIError.missingRepository.localizedDescription
            return
        }
        let cacheHit = !force && cache.detail(for: id) != nil
        if !force, let cached = cache.detail(for: id) {
            setDetail(cached, for: id)
        }
        do {
            let fetchStart = Date()
            let payload = try await repository.sessionMessages(id: id)
            let fetchMS = elapsedMilliseconds(since: fetchStart)
            let detailStart = Date()
            let detail = await Task.detached(priority: .userInitiated) {
                ThreadDetail(payload: payload)
            }.value
            let detailMS = elapsedMilliseconds(since: detailStart)
            let applyStart = Date()
            setDetail(detail, for: id)
            detailErrors[id] = nil
            upsertSession(payload.session)
            let applyMS = elapsedMilliseconds(since: applyStart)
            let totalMS = elapsedMilliseconds(since: overallStart)
            sessionStorePerformanceLog.info(
                "thread_load id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) fetch_ms=\(fetchMS, privacy: .public) detail_ms=\(detailMS, privacy: .public) apply_ms=\(applyMS, privacy: .public) total_ms=\(totalMS, privacy: .public) messages=\(detail.messages.count, privacy: .public) events=\(detail.events.count, privacy: .public) activity=\(detail.activity.count, privacy: .public)"
            )
        } catch {
            detailErrors[id] = error.localizedDescription
            let totalMS = elapsedMilliseconds(since: overallStart)
            sessionStorePerformanceLog.error(
                "thread_load_error id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) total_ms=\(totalMS, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func createSession(
        agent: String?,
        project: Project?,
        title: String? = nil,
        worktree: Bool = false,
        modelProvider: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil
    ) async throws -> JazSession {
        guard let repository = connection.repository else { throw APIError.missingRepository }
        let title = normalizedOverride(title)
        let model = normalizedOverride(model)
        let reasoningEffort = normalizedOverride(reasoningEffort)
        let request: CreateSessionRequest
        if let agent, !agent.isEmpty {
            request = CreateSessionRequest(
                title: title,
                runtime: "acp",
                agent: agent,
                directory: project?.path,
                worktree: worktree ? true : nil,
                modelProvider: nil,
                model: model,
                reasoningEffort: reasoningEffort
            )
        } else {
            let modelProvider = normalizedOverride(modelProvider)
            request = CreateSessionRequest(
                title: title,
                runtime: nil,
                agent: nil,
                directory: project?.path,
                worktree: worktree ? true : nil,
                modelProvider: modelProvider,
                model: model,
                reasoningEffort: reasoningEffort
            )
        }
        let session = try await repository.createSession(request)
        upsertSession(session)
        return session
    }

    private func normalizedOverride(_ value: String?) -> String? {
        let trimmed = value?.trimmed ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    func setPinned(sessionID: String, pinned: Bool) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        do {
            let session = try await repository.setSessionPinned(id: sessionID, pinned: pinned)
            upsertSession(session)
            updateDetailSession(session)
            await refreshSessionsSilently()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func archive(sessionID: String) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        do {
            let session = try await repository.setSessionArchived(id: sessionID, archived: true)
            removeSession(id: sessionID)
            removeFeedItem(id: sessionID)
            updateDetailSession(session)
            await refreshSessionsSilently()
            await refreshFeedSilently()
            await loadArchivedSessions()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func unarchive(sessionID: String) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        let previous = archivedSessions
        removeArchivedSession(id: sessionID)
        do {
            let session = try await repository.setSessionArchived(id: sessionID, archived: false)
            upsertSession(session)
            updateDetailSession(session)
            await refreshSessionsSilently()
            return nil
        } catch {
            setArchivedSessions(previous)
            return error.localizedDescription
        }
    }

    func markThreadSeen(sessionID: String) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }

        let previousFeedItems = feedItems
        let previousUnread = sessions.first { $0.id == sessionID }?.unread ??
            details[sessionID]?.session.unread
        removeFeedItem(id: sessionID)
        setSessionUnread(sessionID: sessionID, unread: false)

        do {
            let session = try await repository.markThreadSeen(id: sessionID)
            upsertSession(session)
            updateDetailSession(session)
            return nil
        } catch {
            feedItems = previousFeedItems
            if let previousUnread {
                setSessionUnread(sessionID: sessionID, unread: previousUnread)
            }
            return error.localizedDescription
        }
    }

    func queuedMessages(for sessionID: String) -> [QueuedMessage] {
        let messages = details[sessionID]?.session.queuedMessages ??
            sessions.first { $0.id == sessionID }?.queuedMessages
        return QueuedMessage.normalized(messages)
    }

    func queuePrompt(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload]
    ) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else { return nil }

        do {
            let uploaded = try await uploadAttachments(attachments, sessionID: sessionID, repository: repository)
            guard let prompt = QueuedMessage(
                text: trimmed,
                attachmentIDs: uploaded.map(\.id),
                planRequested: planRequested
            ).normalized else { return nil }
            let optimistic = queuedMessages(for: sessionID) + [prompt]
            return await mutateQueue(
                sessionID: sessionID,
                mutation: .append(prompt),
                optimistic: optimistic
            )
        } catch {
            return error.localizedDescription
        }
    }

    private static let queueIdMissingMessage = "Queued prompt is still syncing — try again in a moment."

    func deleteQueuedPrompt(sessionID: String, index: Int) async -> String? {
        let prompts = queuedMessages(for: sessionID)
        guard prompts.indices.contains(index) else { return nil }
        guard let id = prompts[index].id, !id.isEmpty else {
            return Self.queueIdMissingMessage
        }
        return await mutateQueue(
            sessionID: sessionID,
            mutation: .delete(id: id),
            optimistic: prompts.enumerated().compactMap { $0.offset == index ? nil : $0.element }
        )
    }

    func editQueuedPrompt(sessionID: String, index: Int, text: String) async -> String? {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else { return nil }
        var prompts = queuedMessages(for: sessionID)
        guard prompts.indices.contains(index) else { return nil }
        guard let id = prompts[index].id, !id.isEmpty else {
            return Self.queueIdMissingMessage
        }
        prompts[index].text = trimmed
        return await mutateQueue(
            sessionID: sessionID,
            mutation: .edit(id: id, text: trimmed),
            optimistic: prompts
        )
    }

    func moveQueuedPrompt(sessionID: String, from: Int, to: Int) async -> String? {
        var prompts = queuedMessages(for: sessionID)
        guard prompts.indices.contains(from),
              prompts.indices.contains(to),
              from != to
        else { return nil }
        let prompt = prompts.remove(at: from)
        prompts.insert(prompt, at: to)
        let ids = prompts.compactMap(\.id)
        guard ids.count == prompts.count else {
            return Self.queueIdMissingMessage
        }
        return await mutateQueue(
            sessionID: sessionID,
            mutation: .reorder(ids: ids),
            optimistic: prompts
        )
    }

    func steerQueuedPrompt(sessionID: String, index: Int) async -> String? {
        let prompts = queuedMessages(for: sessionID)
        guard prompts.indices.contains(index) else { return nil }
        guard let id = prompts[index].id, !id.isEmpty else {
            return Self.queueIdMissingMessage
        }
        let optimistic = prompts.enumerated().compactMap { $0.offset == index ? nil : $0.element }
        let result = await mutateQueue(
            sessionID: sessionID,
            mutation: .steer(id: id),
            optimistic: optimistic
        )
        if result == nil {
            await loadThread(id: sessionID, force: true)
            await refreshSessions()
        }
        return result
    }

    func setDetail(_ detail: ThreadDetail, for id: String) {
        details[id] = detail
        detailRevisions[id, default: 0] += 1
        cache.setDetail(detail, for: id)
    }

    func mergeLiveEvent(_ event: SessionEvent, for sessionID: String) {
        guard var detail = details[sessionID] else { return }
        detail.events = SessionEventLogic.merge(detail.events, with: event)
        setDetail(detail, for: sessionID)
    }

    func updateSessionStatus(sessionID: String, status: String, error: String? = nil, attentionAt: String? = nil) {
        let candidateAttentionAt = attentionAt ?? ISODate.format(Date())
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].status = status
            sessions[index].error = error
            sessions[index].lastAttentionAt = newestTimestamp(
                sessions[index].lastAttentionAt,
                candidateAttentionAt
            )
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.status = status
            detail.session.error = error
            detail.session.lastAttentionAt = newestTimestamp(
                detail.session.lastAttentionAt,
                candidateAttentionAt
            )
            setDetail(detail, for: sessionID)
        }
    }

    func upsertSession(_ session: JazSession) {
        if session.archived == true {
            removeSession(id: session.id)
            upsertArchivedSession(session)
            return
        }

        removeArchivedSession(id: session.id)
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
        sessionItems = SessionGrouping.groupForDisplay(sessions)
        cache.setSessions(sessions)
    }

    private func setSessions(_ loaded: [JazSession]) {
        sessions = loaded
        sessionItems = SessionGrouping.groupForDisplay(loaded)
        cache.setSessions(loaded)
    }

    private func upsertProject(_ project: Project) {
        if let index = projects.firstIndex(where: { $0.path == project.path }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
    }

    private func refreshSessionsSilently() async {
        guard let repository = connection.repository else { return }
        guard !sessionsRefreshInFlight else { return }
        sessionsRefreshInFlight = true
        defer { sessionsRefreshInFlight = false }
        do {
            let loaded = try await repository.listSessions()
            setSessions(loaded)
            sessionsError = nil
        } catch {
            sessionsError = error.localizedDescription
        }
    }

    private func refreshFeedSilently() async {
        guard let repository = connection.repository else { return }
        guard !feedRefreshInFlight else { return }
        feedRefreshInFlight = true
        defer { feedRefreshInFlight = false }
        do {
            feedItems = try await repository.listFeed()
            feedError = nil
        } catch {
            feedError = error.localizedDescription
        }
    }

    private func setArchivedSessions(_ loaded: [JazSession]) {
        archivedSessions = loaded
        archivedSessionItems = SessionGrouping.groupForDisplay(loaded)
    }

    private func upsertArchivedSession(_ session: JazSession) {
        if let index = archivedSessions.firstIndex(where: { $0.id == session.id }) {
            archivedSessions[index] = session
        } else {
            archivedSessions.insert(session, at: 0)
        }
        archivedSessionItems = SessionGrouping.groupForDisplay(archivedSessions)
    }

    private func updateDetailSession(_ session: JazSession) {
        guard var detail = details[session.id] else { return }
        detail.session = session
        setDetail(detail, for: session.id)
    }

    private func setSessionUnread(sessionID: String, unread: Bool) {
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].unread = unread
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.unread = unread
            setDetail(detail, for: sessionID)
        }
    }

    private func removeFeedItem(id: String) {
        feedItems.removeAll { $0.id == id }
    }

    private func uploadAttachments(
        _ attachments: [AttachmentUpload],
        sessionID: String,
        repository: any SessionRepository
    ) async throws -> [Attachment] {
        guard !attachments.isEmpty else { return [] }
        var uploaded: [Attachment] = []
        for attachment in attachments {
            uploaded.append(try await repository.uploadAttachment(sessionID: sessionID, attachment: attachment))
        }
        return uploaded
    }

    private func mutateQueue(
        sessionID: String,
        mutation: QueueMutationRequest,
        optimistic: [QueuedMessage]
    ) async -> String? {
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        let previous = queuedMessages(for: sessionID)
        setQueuedMessages(optimistic, for: sessionID)
        do {
            let session = try await repository.mutateQueue(sessionID: sessionID, mutation: mutation)
            upsertSession(session)
            updateDetailSession(session)
            return nil
        } catch {
            setQueuedMessages(previous, for: sessionID)
            await loadThread(id: sessionID, force: true)
            return error.localizedDescription
        }
    }

    private func setQueuedMessages(_ messages: [QueuedMessage], for sessionID: String) {
        let normalized = QueuedMessage.normalized(messages)
        let stored = normalized.isEmpty ? Optional<[QueuedMessage]>.none : normalized
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].queuedMessages = stored
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.queuedMessages = stored
            setDetail(detail, for: sessionID)
        }
    }

    private func removeSession(id: String) {
        sessions.removeAll { $0.id == id || $0.parentID == id }
        sessionItems = SessionGrouping.groupForDisplay(sessions)
        cache.setSessions(sessions)
    }

    private func removeArchivedSession(id: String) {
        archivedSessions.removeAll { $0.id == id || $0.parentID == id }
        archivedSessionItems = SessionGrouping.groupForDisplay(archivedSessions)
    }

    private func isFreshlyRunning(_ session: JazSession) -> Bool {
        guard session.status.trimmed.lowercased() == "running" else { return false }
        let signal = SessionLiveness.signal(
            running: true,
            updatedAt: session.updatedAt,
            lastActivityAt: session.lastAttentionAt
        )
        return signal.countsAsCurrentWork
    }

    private func newestTimestamp(_ current: String, _ candidate: String) -> String {
        guard let currentDate = ISODate.parse(current),
              let candidateDate = ISODate.parse(candidate)
        else { return candidate }
        return candidateDate >= currentDate ? candidate : current
    }
}

private func elapsedMilliseconds(since start: Date) -> Int {
    max(0, Int(Date().timeIntervalSince(start) * 1_000))
}
