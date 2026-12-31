import Foundation
import Observation

@MainActor
@Observable
final class SessionStore {
    let connection: ConnectionStore
    let cache: any ThreadCache
    /// The files composers hold for this connection's threads, and their uploads.
    let uploads: AttachmentUploadStore
    let messageReactions = MessageReactionStore()
    private let history = ThreadHistoryPagination()

    private(set) var sessions: [JazSession] = []
    @ObservationIgnored var onThreadRefresh: (([JazSession], [JazSession]) -> Void)?
    private(set) var sessionItems: [SessionListItem] = []
    private(set) var archivedSessions: [JazSession] = []
    private(set) var archivedSessionItems: [SessionListItem] = []
    private(set) var details: [String: ThreadDetail] = [:]
    private(set) var detailRevisions: [String: Int] = [:]
    private var initialTurns: [String: LiveTurn] = [:]
    var outbox = SentMessageOutbox()
    @ObservationIgnored var threadLoads = ThreadLoadOrder()
    /// The server's agent settings, with each agent's models from its own list once it answers.
    var agentSettings: AgentSettings? {
        guard var settings = serverAgentSettings else { return nil }
        for (agent, models) in agentModels {
            settings.setModels(models, for: agent)
        }
        return settings
    }
    private var serverAgentSettings: AgentSettings?
    /// The lists answered so far, kept across settings snapshots.
    private var agentModels: [String: [ModelCatalogEntry]] = [:]
    /// Why an agent's model list could not be read.
    private(set) var agentModelErrors: [String: String] = [:]
    private(set) var projects: [Project] = []
    private(set) var hasLoadedProjects = false

    private(set) var threadSearchResults: [ThreadSearchResult] = []
    private(set) var isSearchingThreads = false
    var threadSearchError: String?

    var isLoadingSessions = false
    var isLoadingArchivedSessions = false
    var isLoadingMetadata = false
    var sessionsError: String?
    var archivedSessionsError: String?
    var metadataError: String?
    var detailErrors: [String: String] = [:]
    var loadingEarlierMessages: Set<String> { history.loading }
    var historyErrors: [String: String] { history.errors }
    private var sessionsRefreshInFlight = false
    /// Threads whose archive request is in flight. They have already left the
    /// list, so a refresh answered before the archive lands must not restore them.
    private var archivingSessionIDs: Set<String> = []
    @ObservationIgnored var queueGeneration = UUID()
    @ObservationIgnored private var metadataLoad: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var queueMutations: [String: (id: UUID, task: Task<String?, Never>)] = [:]
    @ObservationIgnored var preparedTimelineCache = PreparedTimelineCache()

    init(connection: ConnectionStore, cache: any ThreadCache) {
        self.connection = connection
        self.cache = cache
        uploads = AttachmentUploadStore(connection: connection)
        sessions = cache.sessions()
        sessionItems = SessionGrouping.groupForDisplay(sessions)
        archivedSessions = cache.archivedSessions()
        archivedSessionItems = SessionGrouping.groupForDisplay(archivedSessions)
    }

    func reset(purgeDisk: Bool = true) {
        metadataLoad?.task.cancel()
        metadataLoad = nil
        queueGeneration = UUID()
        for mutation in queueMutations.values {
            mutation.task.cancel()
        }
        queueMutations = [:]
        uploads.reset()
        if purgeDisk {
            cache.clear()
        }
        sessions = []
        sessionItems = []
        archivedSessions = []
        archivedSessionItems = []
        details = [:]
        detailRevisions = [:]
        preparedTimelineCache.removeAll()
        initialTurns = [:]
        outbox = SentMessageOutbox()
        threadLoads = ThreadLoadOrder()
        serverAgentSettings = nil
        agentModels = [:]
        agentModelErrors = [:]
        projects = []
        hasLoadedProjects = false
        isLoadingSessions = false
        isLoadingArchivedSessions = false
        isLoadingMetadata = false
        sessionsError = nil
        archivedSessionsError = nil
        metadataError = nil
        detailErrors = [:]
        history.clear()
        messageReactions.clear()
        sessionsRefreshInFlight = false
        archivingSessionIDs = []
    }

    func replaceScopeLists(active: [JazSession], archived: [JazSession]) {
        details = [:]
        detailRevisions = [:]
        preparedTimelineCache.removeAll()
        detailErrors = [:]
        sessions = active
        sessionItems = SessionGrouping.groupForDisplay(active)
        archivedSessions = archived
        archivedSessionItems = SessionGrouping.groupForDisplay(archived)
    }

    @discardableResult
    func installDetail(_ detail: ThreadDetail, for id: String) -> Int {
        if let initial = initialTurns[id], initial.isShown,
           detail.messages.contains(where: initial.isCopy) || detail.rejections[initial.sendID.uuidString] != nil {
            initialTurns[id]?.isShown = false
        }
        details[id] = detail
        settleSends(in: id)
        let revision = detailRevisions[id, default: 0] + 1
        detailRevisions[id] = revision
        return revision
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
            guard !Task.isCancelled, connection.repository === repository else { return }
            setSessions(loaded)
        } catch {
            sessionsError = error.localizedDescription
        }
    }

    func pollSessionsUntilCancelled() async {
        while !Task.isCancelled {
            let delay = sessions.contains(where: \.isFreshlyRunning) ? 3.0 : 15.0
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
            serverAgentSettings = settings
            await withTaskGroup(of: Void.self) { group in
                for agent in settings.enabledAgents {
                    group.addTask { @MainActor in
                        await self.loadAgentModels(agent: agent, repository: repository)
                    }
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            metadataError = error.localizedDescription
        }
    }

    private func loadAgentModels(agent: String, repository: any SessionRepository) async {
        agentModelErrors[agent] = nil
        do {
            guard let models = try await repository.agentModels(agent: agent), !Task.isCancelled else { return }
            agentModels[agent] = models
        } catch {
            guard !Task.isCancelled else { return }
            agentModelErrors[agent] = error.localizedDescription
        }
    }

    private func loadProjects(repository: any SessionRepository) async {
        if connection.isCloud {
            projects = []
            hasLoadedProjects = true
            return
        }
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

    func loadEarlierMessages(id: String) async {
        await history.load(id: id, connection: connection, sessions: self)
    }

    func supportsOpeningTurn() async -> Bool {
        await connection.resolveCapabilities()
        return connection.supportsOpeningTurn
    }

    func prepareSessionCreation(
        agent: String?,
        project: Project?,
        title: String? = nil,
        worktree: Bool? = nil,
        modelProvider: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        spaceID: String? = nil,
        environmentID: String? = nil,
        gitRepos: [ThreadGitRepoInput]? = nil,
        openingTurn: InitialMessage? = nil,
        creationID: String? = nil,
        onOpeningTurnAccepted: @escaping () -> Void = {}
    ) throws -> SessionCreation {
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        let agent = agent?.nilIfEmpty
        let request = CreateThread(
            title: title?.trimmed.nilIfEmpty,
            runtime: agent == nil ? nil : "acp",
            agent: agent,
            directory: project?.path,
            worktree: worktree,
            modelProvider: agent == nil ? modelProvider?.trimmed.nilIfEmpty : nil,
            model: model?.trimmed.nilIfEmpty,
            reasoningEffort: reasoningEffort?.trimmed.nilIfEmpty,
            spaceID: spaceID?.trimmed.nilIfEmpty,
            environmentID: environmentID?.trimmed.nilIfEmpty,
            gitRepos: gitRepos,
            clientMessageID: openingTurn == nil ? nil : creationID,
            idempotencyKey: creationID,
            initialMessage: openingTurn
        )
        let create = try repository.prepareSessionCreation(request)
        return {
            guard self.connection.repository === repository else { throw CancellationError() }
            guard self.connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
            let session = try await create()
            if session.openingTurnID != nil { onOpeningTurnAccepted() }
            guard self.connection.repository === repository else { throw CancellationError() }
            self.upsertSession(session)
            return session
        }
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

    func moveSession(sessionID: String, toSpaceID spaceID: String?) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        do {
            let updated = try await repository.moveSession(id: sessionID, toSpaceID: spaceID)
            guard connection.repository === repository else { return nil }
            applySessionUpdate(updated)
            await refreshSessionsSilently()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Removes references to a deleted project from locally cached thread lists and details.
    func clearSpaceID(_ spaceID: String) {
        var changedActive = false
        for index in sessions.indices where sessions[index].spaceID == spaceID {
            sessions[index].spaceID = nil
            changedActive = true
        }
        if changedActive {
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        var changedArchived = false
        for index in archivedSessions.indices where archivedSessions[index].spaceID == spaceID {
            archivedSessions[index].spaceID = nil
            changedArchived = true
        }
        if changedArchived {
            archivedSessionItems = SessionGrouping.groupForDisplay(archivedSessions)
            cache.setArchivedSessions(archivedSessions)
        }
        for (id, var detail) in details where detail.session.spaceID == spaceID {
            detail.session.spaceID = nil
            setDetail(detail, for: id, coalesced: true)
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

    /// Keeps showing the first message of a thread Jaz Cloud created
    /// together with its opening turn. The message is already the thread's,
    /// stored under `sendID`, so nothing is queued; its pictures show from
    /// the copies sent.
    func adoptOpeningTurn(
        sessionID: String,
        text: String,
        attachments: [AttachmentUpload],
        at: Date,
        sendID: UUID
    ) async {
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: sessionID)
        }
        await showFirstMessage(
            sessionID: sessionID,
            text: text,
            attachments: attachments.map { LiveAttachment($0, uploading: false) },
            at: at,
            sendID: sendID
        )
    }

    /// Holds a new thread's first message as sent and loads the thread, so
    /// it opens with the message already in place: the thread shows this
    /// copy from its first frame until its stored messages hold the
    /// message, and draws that as the same row.
    func showFirstMessage(
        sessionID: String,
        text: String,
        attachments: [LiveAttachment],
        at: Date,
        sendID: UUID
    ) async {
        var turn = LiveTurn(
            sessionID: sessionID,
            user: text.trimmed,
            actorUserID: connection.cloudProfile?.userID,
            attachments: attachments,
            transcriptMatch: .textAndAttachments,
            at: at,
            sendID: sendID
        )
        // The server took it; the thread shows it until it is recorded.
        turn.end()
        initialTurns[sessionID] = turn
        await loadThread(id: sessionID)
    }

    func endSend(_ sendID: UUID, in sessionID: String, failure: String?) {
        guard outbox.update(sendID, in: sessionID, { $0.end(failure: failure) }) else { return }
        settleSends(in: sessionID)
    }

    private func settleSends(in sessionID: String) {
        guard outbox.hasSends(in: sessionID) else { return }
        let session = queueSession(sessionID)
        outbox.settle(
            sessionID,
            against: details[sessionID]?.messages ?? [],
            deliveries: details[sessionID]?.outbox ?? [],
            waiting: (session?.queuedMessages ?? []) + (session?.pendingSteers ?? [])
        )
    }

    func initialTurn(for sessionID: String) -> LiveTurn? {
        initialTurns[sessionID]
    }

    func setDetail(_ detail: ThreadDetail, for id: String, coalesced: Bool = false) {
        installDetail(detail, for: id)
        cache.setDetail(detail, for: id, coalesced: coalesced)
    }

    func updateSessionStatus(sessionID: String, status: String, error: String? = nil, attentionAt: String? = nil) {
        let candidateAttentionAt = attentionAt ?? ISODate.format(Date())
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].status = status
            sessions[index].error = error
            sessions[index].lastAttentionAt = ISODate.later(sessions[index].lastAttentionAt, candidateAttentionAt)
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.status = status
            detail.session.error = error
            detail.session.lastAttentionAt = ISODate.later(detail.session.lastAttentionAt, candidateAttentionAt)
            setDetail(detail, for: sessionID, coalesced: true)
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
            onThreadRefresh?([sessions[index]], [session])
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
    @discardableResult
    func refreshSession(id: String) async -> Bool {
        guard let repository = connection.repository,
              let session = try? await repository.session(id: id, refreshing: queueSession(id)),
              !Task.isCancelled, connection.repository === repository else { return false }
        if !showsNewerSnapshot(than: session) { applySessionUpdate(session) }
        return true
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
        onThreadRefresh?(sessions, visible)
        sessions = visible
        sessionItems = SessionGrouping.groupForDisplay(visible)
        cache.setSessions(visible)
    }

    private func isBeingArchived(_ session: JazSession) -> Bool {
        archivingSessionIDs.contains(session.id) || archivingSessionIDs.contains(session.parentID ?? "")
    }

    private func refreshSessionsSilently() async {
        guard let repository = connection.repository else { return }
        guard !sessionsRefreshInFlight else { return }
        sessionsRefreshInFlight = true
        defer { sessionsRefreshInFlight = false }
        do {
            let loaded = try await repository.listSessions()
            guard !Task.isCancelled, connection.repository === repository else { return }
            setSessions(loaded)
            sessionsError = nil
        } catch {
            sessionsError = error.localizedDescription
        }
    }

    private func setArchivedSessions(_ loaded: [JazSession]) {
        archivedSessions = loaded
        archivedSessionItems = SessionGrouping.groupForDisplay(loaded)
        cache.setArchivedSessions(loaded)
    }

    private func upsertArchivedSession(_ session: JazSession) {
        if let index = archivedSessions.firstIndex(where: { $0.id == session.id }) {
            archivedSessions[index] = session
        } else {
            archivedSessions.insert(session, at: 0)
        }
        archivedSessionItems = SessionGrouping.groupForDisplay(archivedSessions)
        cache.setArchivedSessions(archivedSessions)
    }

    private func updateDetailSession(_ session: JazSession) {
        guard var detail = details[session.id] else {
            // A queue receipt can arrive before the first transcript.
            settleSends(in: session.id)
            return
        }
        var updated = session
        if updated.status == "error", updated.error?.trimmed.nilIfEmpty == nil {
            updated.error = detail.session.error?.trimmed.nilIfEmpty ?? detail.acpError?.trimmed.nilIfEmpty
        }
        detail.session = updated
        setDetail(detail, for: session.id, coalesced: true)
    }

    func updateQueue(_ sessionID: String, _ update: (inout JazSession) -> Void) {
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            update(&sessions[index])
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            update(&detail.session)
            setDetail(detail, for: sessionID)
        } else {
            settleSends(in: sessionID)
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
        cache.setArchivedSessions(archivedSessions)
    }
}
