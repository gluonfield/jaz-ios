import Foundation
import Observation
import os

private let sessionStorePerformanceLog = Logger(subsystem: "jaz.ios", category: "SessionStorePerformance")

@MainActor
@Observable
final class SessionStore {
    private let connection: ConnectionStore
    private let cache: any ThreadCache
    /// The files composers hold for this connection's threads, and their uploads.
    let uploads: AttachmentUploadStore

    private(set) var sessions: [JazSession] = []
    private(set) var sessionItems: [SessionListItem] = []
    private(set) var archivedSessions: [JazSession] = []
    private(set) var archivedSessionItems: [SessionListItem] = []
    private(set) var details: [String: ThreadDetail] = [:]
    private(set) var detailRevisions: [String: Int] = [:]
    private var initialTurns: [String: LiveTurn] = [:]
    /// Told whenever a thread's stored messages may have changed, so a sent
    /// message can hand over to its stored copy.
    @ObservationIgnored var onTranscriptChange: ((String) -> Void)?
    /// How many loads of each thread have begun, and the latest of them to
    /// have been shown. An answer to an earlier request that arrives after a
    /// later one's would put back a transcript the thread has moved past.
    @ObservationIgnored private var threadLoadsBegun: [String: Int] = [:]
    @ObservationIgnored private var threadLoadShown: [String: Int] = [:]
    private(set) var agentSettings: AgentSettings?
    private(set) var projects: [Project] = []
    private(set) var hasLoadedProjects = false
    private(set) var filesystemDirs: [String: FilesystemDirs] = [:]

    private(set) var threadSearchResults: [ThreadSearchResult] = []
    private(set) var isSearchingThreads = false
    var threadSearchError: String?

    var isLoadingSessions = false
    var isLoadingArchivedSessions = false
    var isLoadingMetadata = false
    var loadingFilesystemDirs: Set<String> = []
    var sessionsError: String?
    var archivedSessionsError: String?
    var metadataError: String?
    var detailErrors: [String: String] = [:]
    private(set) var loadingEarlierMessages: Set<String> = []
    private(set) var historyErrors: [String: String] = [:]
    var filesystemDirErrors: [String: String] = [:]
    private var sessionsRefreshInFlight = false
    /// Threads whose archive request is in flight. They have already left the
    /// list, so a refresh answered before the archive lands must not restore them.
    private var archivingSessionIDs: Set<String> = []
    private var queueGeneration = UUID()
    @ObservationIgnored private var metadataLoad: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var queueMutations: [String: (id: UUID, task: Task<String?, Never>)] = [:]

    init(connection: ConnectionStore, cache: any ThreadCache) {
        self.connection = connection
        self.cache = cache
        uploads = AttachmentUploadStore(connection: connection)
        sessions = cache.sessions()
        sessionItems = SessionGrouping.groupForDisplay(sessions)
    }

    func reset() {
        metadataLoad?.task.cancel()
        metadataLoad = nil
        queueGeneration = UUID()
        for mutation in queueMutations.values {
            mutation.task.cancel()
        }
        queueMutations = [:]
        uploads.reset()
        cache.clear()
        sessions = []
        sessionItems = []
        archivedSessions = []
        archivedSessionItems = []
        details = [:]
        detailRevisions = [:]
        initialTurns = [:]
        threadLoadsBegun = [:]
        threadLoadShown = [:]
        agentSettings = nil
        projects = []
        hasLoadedProjects = false
        filesystemDirs = [:]
        isLoadingSessions = false
        isLoadingArchivedSessions = false
        isLoadingMetadata = false
        loadingFilesystemDirs = []
        sessionsError = nil
        archivedSessionsError = nil
        metadataError = nil
        detailErrors = [:]
        loadingEarlierMessages = []
        historyErrors = [:]
        filesystemDirErrors = [:]
        sessionsRefreshInFlight = false
        archivingSessionIDs = []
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
        if let metadataLoad {
            await metadataLoad.task.value
            return
        }
        guard let repository = connection.repository else {
            metadataError = APIError.missingRepository.localizedDescription
            return
        }
        isLoadingMetadata = true
        metadataError = nil
        let id = UUID()
        let task = Task {
            async let settings: Void = loadAgentSettings(repository: repository)
            async let projects: Void = loadProjects(repository: repository)
            _ = await (settings, projects)
        }
        metadataLoad = (id, task)
        await task.value
        guard metadataLoad?.id == id else { return }
        metadataLoad = nil
        isLoadingMetadata = false
    }

    private func loadAgentSettings(repository: any SessionRepository) async {
        do {
            let settings = try await repository.agentSettings()
            guard !Task.isCancelled else { return }
            agentSettings = settings
        } catch {
            guard !Task.isCancelled else { return }
            metadataError = error.localizedDescription
        }
    }

    private func loadProjects(repository: any SessionRepository) async {
        do {
            let loaded = try await repository.projects()
            guard !Task.isCancelled else { return }
            projects = loaded
            hasLoadedProjects = true
        } catch {
            guard !Task.isCancelled else { return }
            metadataError = error.localizedDescription
        }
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
            hasLoadedProjects = true
        } catch {
            upsertProject(project)
        }
        return project
    }

    /// Loads the thread's latest page. False when it could not be read, and
    /// the thread still shows what it had.
    @discardableResult
    func loadThread(id: String, force: Bool = false) async -> Bool {
        let overallStart = Date()
        guard let repository = connection.repository else {
            detailErrors[id] = APIError.missingRepository.localizedDescription
            return false
        }
        let cacheHit = !force && cache.detail(for: id) != nil
        if !force, let cached = cache.detail(for: id) {
            setDetail(cached, for: id)
        }
        threadLoadsBegun[id, default: 0] += 1
        let load = threadLoadsBegun[id, default: 0]
        do {
            let fetchStart = Date()
            let payload = try await repository.sessionMessages(id: id)
            let fetchMS = elapsedMilliseconds(since: fetchStart)
            let detailStart = Date()
            var detail = await Task.detached(priority: .userInitiated) {
                ThreadDetail(payload: payload)
            }.value
            guard !Task.isCancelled else { return false }
            // A later load already answered: the thread shows newer messages.
            guard load > threadLoadShown[id, default: 0] else { return true }
            threadLoadShown[id] = load
            if let previous = details[id] {
                detail.preserveHistory(from: previous)
            }
            // A load that started before a queue change can finish after it.
            detail.session = keepingNewerQueue(detail.session)
            let detailMS = elapsedMilliseconds(since: detailStart)
            let applyStart = Date()
            setDetail(detail, for: id)
            detailErrors[id] = nil
            upsertSession(detail.session)
            let applyMS = elapsedMilliseconds(since: applyStart)
            let totalMS = elapsedMilliseconds(since: overallStart)
            sessionStorePerformanceLog.info(
                "thread_load id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) fetch_ms=\(fetchMS, privacy: .public) detail_ms=\(detailMS, privacy: .public) apply_ms=\(applyMS, privacy: .public) total_ms=\(totalMS, privacy: .public) messages=\(detail.messages.count, privacy: .public) events=\(detail.events.count, privacy: .public) activity=\(detail.activity.count, privacy: .public)"
            )
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            detailErrors[id] = error.localizedDescription
            let totalMS = elapsedMilliseconds(since: overallStart)
            sessionStorePerformanceLog.error(
                "thread_load_error id=\(id, privacy: .public) cache_hit=\(cacheHit, privacy: .public) total_ms=\(totalMS, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    func loadEarlierMessages(id: String) async {
        guard let repository = connection.repository,
              let cursor = details[id]?.historyCursor,
              !loadingEarlierMessages.contains(id)
        else { return }
        loadingEarlierMessages.insert(id)
        historyErrors[id] = nil
        defer { loadingEarlierMessages.remove(id) }
        do {
            let payload = try await repository.sessionMessages(id: id, before: cursor)
            guard var detail = details[id],
                  detail.historyCursor == cursor,
                  detail.historyRevision == payload.historyRevision
            else { return }
            detail.prependHistory(payload)
            setDetail(detail, for: id)
        } catch APIError.http(status: 409, message: _) {
            await loadThread(id: id, force: true)
            historyErrors[id] = "The conversation changed. Try loading earlier messages again."
        } catch {
            historyErrors[id] = error.localizedDescription
        }
    }

    func createSession(
        agent: String?,
        project: Project?,
        title: String? = nil,
        worktree: Bool = false,
        modelProvider: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        spaceID: String? = nil
    ) async throws -> JazSession {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        let title = normalizedOverride(title)
        let model = normalizedOverride(model)
        let reasoningEffort = normalizedOverride(reasoningEffort)
        let spaceID = normalizedOverride(spaceID)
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
                reasoningEffort: reasoningEffort,
                spaceID: spaceID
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
                reasoningEffort: reasoningEffort,
                spaceID: spaceID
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
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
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

    /// The thread leaves the list at once and the rows below close the gap; a
    /// failed request puts it back where it was.
    func archive(sessionID: String) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        let previous = sessions
        archivingSessionIDs.insert(sessionID)
        removeSession(id: sessionID)
        do {
            let session = try await repository.setSessionArchived(id: sessionID, archived: true)
            archivingSessionIDs.remove(sessionID)
            updateDetailSession(session)
            upsertArchivedSession(session)
            await refreshSessionsSilently()
            await loadArchivedSessions()
            return nil
        } catch {
            archivingSessionIDs.remove(sessionID)
            restoreSessions(from: previous) { $0.id == sessionID || $0.parentID == sessionID }
            return error.localizedDescription
        }
    }

    func unarchive(sessionID: String) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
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

    /// Puts back the matching sessions of an earlier list at their old
    /// positions, keeping whatever the list gained since.
    private func restoreSessions(from previous: [JazSession], where matches: (JazSession) -> Bool) {
        var next = sessions
        for (index, session) in previous.enumerated() where matches(session) {
            guard !next.contains(where: { $0.id == session.id }) else { continue }
            next.insert(session, at: min(index, next.count))
        }
        setSessions(next)
    }

    func queuedMessages(for sessionID: String) -> [QueuedMessage] {
        if let detail = details[sessionID] {
            return QueuedMessage.normalized(detail.session.queuedMessages)
        }
        return QueuedMessage.normalized(sessions.first { $0.id == sessionID }?.queuedMessages)
    }

    func queuePrompt(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload]
    ) async -> String? {
        if case let .failed(message) = await appendPrompt(
            sessionID: sessionID,
            text: text,
            planRequested: planRequested,
            attachments: attachments
        ) {
            return message
        }
        return nil
    }

    /// Queues a new thread's first message and keeps showing it as sent. The
    /// backend claims an idle thread's prompt within the queue request but
    /// records the message only once the newly started agent accepts it, so
    /// the thread shows this copy until then. Loading the thread brings the
    /// claimed state: running, nothing queued, the agent starting.
    func startThread(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload],
        at: Date
    ) async -> String? {
        switch await appendPrompt(
            sessionID: sessionID,
            text: text,
            planRequested: planRequested,
            attachments: attachments
        ) {
        case let .failed(message):
            return message
        case .skipped:
            return nil
        case let .queued(uploaded):
            initialTurns[sessionID] = LiveTurn(
                sessionID: sessionID,
                user: text.trimmed,
                attachments: uploaded.map {
                    LiveAttachment(
                        id: $0.id,
                        name: $0.name,
                        uri: $0.uri,
                        mimeType: $0.mimeType,
                        size: $0.size,
                        serverPath: $0.serverPath,
                        uploading: false
                    )
                },
                delivery: .accepted,
                ended: true,
                at: at
            )
            await loadThread(id: sessionID)
            return nil
        }
    }

    /// A new thread's first message until the backend records it. A thread the
    /// backend reports stopped without it (the prompt restored to its queue)
    /// shows the backend's state instead.
    func initialTurn(for sessionID: String) -> LiveTurn? {
        guard let turn = initialTurns[sessionID] else { return nil }
        guard let detail = details[sessionID] else { return turn }
        guard !detail.messages.contains(where: { $0.role == "user" }),
              detail.session.status.trimmed.lowercased() == "running"
        else { return nil }
        return turn
    }

    private enum PromptAppend {
        /// Queued, with its attachments as uploaded.
        case queued([Attachment])
        /// Nothing to send, or the connection changed while uploading.
        case skipped
        case failed(String)
    }

    private func appendPrompt(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload]
    ) async -> PromptAppend {
        guard connection.canWriteWorkspace else {
            return .failed(ConnectionStore.viewerReadOnlyMessage)
        }
        guard let repository = connection.repository else {
            return .failed(APIError.missingRepository.localizedDescription)
        }
        let trimmed = text.trimmed
        guard !trimmed.isEmpty || !attachments.isEmpty else { return .skipped }

        let generation = queueGeneration
        do {
            let uploaded = try await uploads.uploaded(attachments, sessionID: sessionID)
            guard queueIsCurrent(generation, repository: repository),
                  let prompt = QueuedMessage(
                      text: trimmed,
                      attachmentIDs: uploaded.map(\.id),
                      planRequested: planRequested
                  ).normalized
            else { return .skipped }
            if let error = await mutateQueue(sessionID: sessionID, mutation: .append(prompt)) {
                return .failed(error)
            }
            return .queued(uploaded)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static let queueIdMissingMessage = "Queued prompt is still syncing — try again in a moment."
    private static let queueChangedMessage = "Queued prompts changed — refresh and try again."

    func deleteQueuedPrompt(sessionID: String, id: String) async -> String? {
        await mutateQueue(sessionID: sessionID, mutation: .delete(id: id))
    }

    func editQueuedPrompt(sessionID: String, id: String, text: String) async -> String? {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else {
            return nil
        }
        return await mutateQueue(sessionID: sessionID, mutation: .edit(id: id, text: trimmed))
    }

    func reorderQueuedPrompts(sessionID: String, ids: [String]) async -> String? {
        await mutateQueue(sessionID: sessionID, mutation: .reorder(ids: ids))
    }

    func steerQueuedPrompt(sessionID: String, id: String) async -> String? {
        await mutateQueue(sessionID: sessionID, mutation: .steer(id: id))
    }

    /// Delivers a prompt into the running turn. It is queued first, so a failed
    /// steer leaves it waiting rather than lost.
    func sendPromptNow(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload]
    ) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        if let cloudRepo = connection.cloudRepository, attachments.isEmpty {
            let trimmed = text.trimmed
            guard !trimmed.isEmpty else { return nil }
            do {
                try await cloudRepo.steerThread(id: sessionID, text: trimmed, mode: .steer)
                updateSessionStatus(sessionID: sessionID, status: "running")
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        let existing = Set(queuedMessages(for: sessionID).compactMap(\.id))
        if let error = await queuePrompt(
            sessionID: sessionID,
            text: text,
            planRequested: planRequested,
            attachments: attachments
        ) {
            return error
        }
        // No new entry means the finished turn already took it from the queue.
        guard let id = queuedMessages(for: sessionID).compactMap(\.id).last(where: { !existing.contains($0) }) else {
            return nil
        }
        return await steerQueuedPrompt(sessionID: sessionID, id: id)
    }

    func setDetail(_ detail: ThreadDetail, for id: String) {
        let messagesChanged = details[id]?.messages != detail.messages
        details[id] = detail
        detailRevisions[id, default: 0] += 1
        cache.setDetail(detail, for: id)
        if messagesChanged {
            onTranscriptChange?(id)
        }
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
        // A bot's thread loads like any other but stays out of Chats.
        guard !session.isSourced else { return }
        if session.archived == true {
            removeSession(id: session.id)
            upsertArchivedSession(session)
            return
        }
        guard !isBeingArchived(session) else { return }

        removeArchivedSession(id: session.id)
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
        sessionItems = SessionGrouping.groupForDisplay(sessions)
        cache.setSessions(sessions)
    }

    func applySessionUpdate(_ session: JazSession) {
        upsertSession(session)
        updateDetailSession(session)
    }

    /// Shows a thread's latest record: its title, status, usage, model and
    /// queue. The transcript stays as it is.
    func refreshSession(id: String) async {
        guard let repository = connection.repository,
              let session = try? await repository.session(id: id),
              connection.repository?.baseURL == repository.baseURL,
              !showsNewerSnapshot(than: session)
        else { return }
        applySessionUpdate(session)
    }

    func unreadState(_ sessionID: String) -> Bool? {
        sessions.first { $0.id == sessionID }?.unread ??
            details[sessionID]?.session.unread
    }

    func setUnread(sessionID: String, unread: Bool) {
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

    private func setSessions(_ loaded: [JazSession]) {
        let visible = archivingSessionIDs.isEmpty ? loaded : loaded.filter { !isBeingArchived($0) }
        sessions = visible
        sessionItems = SessionGrouping.groupForDisplay(visible)
        cache.setSessions(visible)
    }

    private func isBeingArchived(_ session: JazSession) -> Bool {
        archivingSessionIDs.contains(session.id) || archivingSessionIDs.contains(session.parentID ?? "")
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

    private func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        let previous = queueMutations[sessionID]?.task
        let generation = queueGeneration
        let operationID = UUID()
        let task = Task { @MainActor in
            _ = await previous?.value
            guard self.queueIsCurrent(generation, repository: repository) else {
                return Optional<String>.none
            }
            return await self.performQueueMutation(
                sessionID: sessionID,
                mutation: mutation,
                repository: repository,
                generation: generation
            )
        }
        queueMutations[sessionID] = (operationID, task)
        let result = await task.value
        if queueMutations[sessionID]?.id == operationID {
            queueMutations[sessionID] = nil
        }
        return result
    }

    private func performQueueMutation(
        sessionID: String,
        mutation: QueueMutationRequest,
        repository: any SessionRepository,
        generation: UUID
    ) async -> String? {
        let previous = queuedMessages(for: sessionID)
        var optimistic = previous
        switch mutation {
        case let .append(message):
            optimistic.append(message)
        case let .reorder(ids):
            let currentIDs = previous.compactMap(\.id)
            guard currentIDs.count == previous.count, !currentIDs.contains("") else {
                return Self.queueIdMissingMessage
            }
            guard ids.count == currentIDs.count,
                  Set(ids).count == ids.count,
                  Set(ids) == Set(currentIDs)
            else {
                return Self.queueChangedMessage
            }
            if ids == currentIDs {
                return nil
            }
            let byID = Dictionary(uniqueKeysWithValues: zip(currentIDs, previous))
            optimistic = ids.compactMap { byID[$0] }
        case let .delete(id), let .steer(id), let .edit(id, _):
            guard !id.isEmpty else {
                return Self.queueIdMissingMessage
            }
            guard let index = previous.firstIndex(where: { $0.id == id }) else {
                return Self.queueChangedMessage
            }
            if case let .edit(_, text) = mutation {
                optimistic[index].text = text
            } else {
                optimistic.remove(at: index)
            }
        }
        setQueuedMessages(optimistic, for: sessionID)
        let optimisticSession = queueSession(sessionID)
        do {
            let session = try await repository.mutateQueue(sessionID: sessionID, mutation: mutation)
            guard queueIsCurrent(generation, repository: repository) else {
                return nil
            }
            // Live events that changed the thread meanwhile keep their fields.
            if queueSession(sessionID) == optimisticSession {
                applySessionUpdate(session)
            } else {
                applyQueue(of: session)
            }
        } catch {
            guard queueIsCurrent(generation, repository: repository) else {
                return nil
            }
            // The server may have saved a change whose response was lost, so
            // the thread shows the server's queue rather than a guess.
            let server = try? await repository.session(id: sessionID)
            guard queueIsCurrent(generation, repository: repository) else {
                return nil
            }
            guard let server else {
                if queuedMessages(for: sessionID) == optimistic {
                    setQueuedMessages(previous, for: sessionID)
                }
                return error.localizedDescription
            }
            applyQueue(of: server)
            guard mutation.isApplied(to: previous, in: QueuedMessage.normalized(server.queuedMessages)) else {
                return error.localizedDescription
            }
        }
        if case .steer = mutation {
            await reloadSteeredThread(sessionID: sessionID, repository: repository, generation: generation)
        }
        return nil
    }

    /// Whether the thread shows a server snapshot newer than `snapshot`. One
    /// stamped earlier was read before it, so its queue is out of date.
    private func showsNewerSnapshot(than snapshot: JazSession) -> Bool {
        guard let shown = queueSession(snapshot.id).flatMap({ ISODate.parse($0.updatedAt) }),
              let read = ISODate.parse(snapshot.updatedAt)
        else {
            return false
        }
        return shown > read
    }

    /// `snapshot`, keeping the queue the thread shows from a newer one.
    private func keepingNewerQueue(_ snapshot: JazSession) -> JazSession {
        guard showsNewerSnapshot(than: snapshot), let shown = queueSession(snapshot.id) else {
            return snapshot
        }
        var session = snapshot
        session.queuedMessages = shown.queuedMessages
        session.updatedAt = shown.updatedAt
        return session
    }

    /// Shows a server snapshot's queue unless the thread shows a newer one.
    private func applyQueue(of snapshot: JazSession) {
        guard !showsNewerSnapshot(than: snapshot) else {
            return
        }
        setQueuedMessages(snapshot.queuedMessages ?? [], for: snapshot.id, updatedAt: snapshot.updatedAt)
    }

    private func queueSession(_ sessionID: String) -> JazSession? {
        details[sessionID]?.session ?? sessions.first { $0.id == sessionID }
    }

    private func queueIsCurrent(_ generation: UUID, repository: any SessionRepository) -> Bool {
        generation == queueGeneration && !Task.isCancelled && connection.repository?.baseURL == repository.baseURL
    }

    /// Reloads the thread to show a steered prompt in its turn, unless live
    /// events changed the thread meanwhile.
    private func reloadSteeredThread(sessionID: String, repository: any SessionRepository, generation: UUID) async {
        let revision = detailRevisions[sessionID]
        let previous = queueSession(sessionID)
        do {
            let payload = try await repository.sessionMessages(id: sessionID)
            guard queueIsCurrent(generation, repository: repository),
                  queueSession(sessionID) == previous,
                  detailRevisions[sessionID] == revision
            else {
                return
            }
            var detail = ThreadDetail(payload: payload)
            if let existing = details[sessionID] {
                detail.preserveHistory(from: existing)
            }
            setDetail(detail, for: sessionID)
            upsertSession(payload.session)
        } catch {
            // The live stream brings the steered prompt when this cannot.
        }
    }

    /// Sets the queue shown. A server snapshot's queue brings its `updatedAt`.
    private func setQueuedMessages(_ messages: [QueuedMessage], for sessionID: String, updatedAt: String? = nil) {
        let normalized = QueuedMessage.normalized(messages)
        let stored = normalized.isEmpty ? Optional<[QueuedMessage]>.none : normalized
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].queuedMessages = stored
            if let updatedAt {
                sessions[index].updatedAt = newestTimestamp(sessions[index].updatedAt, updatedAt)
            }
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.queuedMessages = stored
            if let updatedAt {
                detail.session.updatedAt = newestTimestamp(detail.session.updatedAt, updatedAt)
            }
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
