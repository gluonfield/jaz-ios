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
    private(set) var sessionItems: [SessionListItem] = []
    private(set) var archivedSessions: [JazSession] = []
    private(set) var archivedSessionItems: [SessionListItem] = []
    private(set) var details: [String: ThreadDetail] = [:]
    private(set) var detailRevisions: [String: Int] = [:]
    private var initialTurns: [String: LiveTurn] = [:]
    /// Told when a thread's stored messages change, so a sent message can
    /// hand over to its stored copy.
    @ObservationIgnored var onTranscriptChange: ((String) -> Void)?
    @ObservationIgnored var threadLoads = ThreadLoadOrder()
    private(set) var agentSettings: AgentSettings?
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
    private var queueGeneration = UUID()
    @ObservationIgnored private var metadataLoad: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var queueMutations: [String: (id: UUID, task: Task<String?, Never>)] = [:]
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
        threadLoads = ThreadLoadOrder()
        agentSettings = nil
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

    func storeHydratedDetail(_ detail: ThreadDetail, for id: String) -> Int {
        details[id] = detail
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
            agentSettings = settings
        } catch {
            guard !Task.isCancelled else { return }
            metadataError = error.localizedDescription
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
        await connection.resolveCloudCapabilities()
        return connection.supportsOpeningTurn
    }

    func prepareSessionCreation(
        agent: String?,
        project: Project?,
        title: String? = nil,
        worktree: Bool = false,
        modelProvider: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        spaceID: String? = nil,
        environmentID: String? = nil,
        gitRepos: [ThreadGitRepoInput]? = nil,
        executorTarget: String? = nil,
        deviceGrantID: String? = nil,
        personalSourcesEnabled: Bool? = nil,
        openingTurn: OpeningTurn? = nil,
        creationID: String? = nil
    ) throws -> SessionCreation {
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let repository = connection.repository else { throw APIError.missingRepository }
        let agent = agent?.nilIfEmpty
        let request = CreateSessionRequest(
            title: title?.trimmed.nilIfEmpty,
            runtime: agent == nil ? nil : "acp",
            agent: agent,
            directory: project?.path,
            worktree: worktree ? true : nil,
            modelProvider: agent == nil ? modelProvider?.trimmed.nilIfEmpty : nil,
            model: model?.trimmed.nilIfEmpty,
            reasoningEffort: reasoningEffort?.trimmed.nilIfEmpty,
            spaceID: spaceID?.trimmed.nilIfEmpty,
            environmentID: environmentID?.trimmed.nilIfEmpty,
            gitRepos: gitRepos?.isEmpty == false ? gitRepos : nil,
            executorTarget: executorTarget?.trimmed.nilIfEmpty,
            deviceGrantID: deviceGrantID?.trimmed.nilIfEmpty,
            personalSourcesEnabled: personalSourcesEnabled,
            openingTurn: openingTurn,
            creationID: creationID
        )
        let create = try repository.prepareSessionCreation(request)
        return {
            guard self.connection.repository === repository else { throw CancellationError() }
            guard self.connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
            let session = try await create()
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
        attachments: [AttachmentUpload],
        clientRequestID: String? = nil,
        reply: MessageReply? = nil
    ) async -> String? {
        if case let .failed(message) = await appendPrompt(
            sessionID: sessionID,
            text: text,
            planRequested: planRequested,
            attachments: attachments,
            clientRequestID: clientRequestID,
            reply: reply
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
        at: Date,
        sendID: UUID,
        onAccepted: () -> Void
    ) async -> String? {
        switch await appendPrompt(
            sessionID: sessionID,
            text: text,
            planRequested: planRequested,
            attachments: attachments,
            clientRequestID: sendID.uuidString
        ) {
        case let .failed(message):
            return message
        case .skipped:
            return "The first message could not be sent."
        case let .queued(uploaded):
            onAccepted()
            await showFirstMessage(
                sessionID: sessionID,
                text: text,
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
                at: at,
                sendID: sendID
            )
            return nil
        }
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
    private func showFirstMessage(
        sessionID: String,
        text: String,
        attachments: [LiveAttachment],
        at: Date,
        sendID: UUID
    ) async {
        var turn = LiveTurn(
            sessionID: sessionID,
            user: text.trimmed,
            attachments: attachments,
            transcriptMatch: connection.isCloud && text.trimmed.isEmpty ? .attachmentNote : .text,
            at: at,
            sendID: sendID
        )
        // The server took it; the thread shows it until it is recorded.
        turn.end()
        initialTurns[sessionID] = turn
        await loadThread(id: sessionID)
    }

    /// The first send remains available to identify its saved row. Show the
    /// optimistic copy only while the agent is starting with an empty transcript.
    func initialTurn(for sessionID: String) -> LiveTurn? {
        guard var turn = initialTurns[sessionID] else { return nil }
        guard let detail = details[sessionID] else { return turn }
        turn.isShown = detail.session.status.trimmed.lowercased() == "running" &&
            !detail.messages.contains(where: { $0.role == "user" })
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
        attachments: [AttachmentUpload],
        clientRequestID: String?,
        reply: MessageReply? = nil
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
                      planRequested: planRequested,
                      contexts: reply.map { [$0.queueContext] },
                      clientRequestID: connection.isCloud ? clientRequestID : nil
                  ).normalized
            else { return .skipped }
            if let error = await mutateQueue(sessionID: sessionID, mutation: .append(prompt)) {
                return .failed(error)
            }
            guard queueIsCurrent(generation, repository: repository) else { return .skipped }
            return .queued(uploaded)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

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
        let generation = queueGeneration
        let repository = connection.repository
        if let error = await mutateQueue(sessionID: sessionID, mutation: .steer(id: id)) {
            return error
        }
        // Without checkpointed live events the thread is read again to show
        // the prompt in its turn. A long thread takes seconds to read, so the
        // read waits until the queue is free for its next change.
        if !connection.supportsSSECheckpoint, let repository {
            await reloadSteeredThread(sessionID: sessionID, repository: repository, generation: generation)
        }
        return nil
    }

    /// Delivers a prompt into the running turn. It is queued first, so a failed
    /// steer leaves it waiting rather than lost.
    func sendPromptNow(
        sessionID: String,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload],
        clientRequestID: String? = nil,
        reply: MessageReply? = nil
    ) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        if let cloudRepo = connection.cloudRepository, !connection.supportsQueueControls, attachments.isEmpty, reply == nil {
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
            attachments: attachments,
            clientRequestID: clientRequestID,
            reply: reply
        ) {
            return error
        }
        // No new entry means the finished turn already took it from the queue.
        let queue = queuedMessages(for: sessionID)
        let id = if connection.isCloud, let clientRequestID {
            queue.first { $0.clientRequestID == clientRequestID }?.id
        } else {
            queue.compactMap(\.id).last { !existing.contains($0) }
        }
        guard let id else { return nil }
        return await steerQueuedPrompt(sessionID: sessionID, id: id)
    }

    func setDetail(_ detail: ThreadDetail, for id: String, coalesced: Bool = false) {
        let messagesChanged = onTranscriptChange != nil && details[id]?.messages != detail.messages
        details[id] = detail
        detailRevisions[id, default: 0] += 1
        cache.setDetail(detail, for: id, coalesced: coalesced)
        if messagesChanged {
            onTranscriptChange?(id)
        }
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
              let session = try? await repository.session(id: id),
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
        guard var detail = details[session.id] else { return }
        var updated = session
        if updated.status == "error", updated.error?.trimmed.nilIfEmpty == nil {
            updated.error = detail.session.error?.trimmed.nilIfEmpty ?? detail.acpError?.trimmed.nilIfEmpty
        }
        detail.session = updated
        setDetail(detail, for: session.id, coalesced: true)
    }

    private func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        if !connection.supportsQueueControls, mutation.requiresQueueControls {
            return "Queue controls are unavailable on this server."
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
        let optimistic: [QueuedMessage]
        switch mutation.preview(in: previous) {
        case let .update(queue): optimistic = queue
        case let .invalid(message): return message
        case .unchanged: return nil
        }
        setQueuedMessages(optimistic, for: sessionID)
        let optimisticSession = queueSession(sessionID)
        do {
            let receipt = try await repository.mutateQueue(sessionID: sessionID, mutation: mutation)
            guard queueIsCurrent(generation, repository: repository) else { return nil }
            let unchanged = queueSession(sessionID) == optimisticSession
            switch receipt {
            case let .session(session):
                if unchanged { applySessionUpdate(session) } else { applyQueue(of: session) }
            case let .queue(queue):
                if unchanged { setQueuedMessages(queue, for: sessionID) } else { await refreshSession(id: sessionID) }
            case let .accepted(waiting):
                if unchanged {
                    let queue = waiting.map { prompt in previous.filter { $0.id != prompt.id } + [prompt] } ?? previous
                    setQueuedMessages(queue, for: sessionID)
                }
                await refreshSession(id: sessionID)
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
        return nil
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
        generation == queueGeneration && !Task.isCancelled && connection.repository === repository
    }

    /// Reloads the thread to show a steered prompt in its turn, unless live
    /// events changed the thread meanwhile.
    private func reloadSteeredThread(sessionID: String, repository: any SessionRepository, generation: UUID) async {
        guard queueIsCurrent(generation, repository: repository) else { return }
        let revision = detailRevisions[sessionID]
        let reactionRevision = messageReactions.revision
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
            messageReactions.acceptSnapshot(payload, through: reactionRevision)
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
                sessions[index].updatedAt = ISODate.later(sessions[index].updatedAt, updatedAt)
            }
            sessionItems = SessionGrouping.groupForDisplay(sessions)
            cache.setSessions(sessions)
        }
        if var detail = details[sessionID] {
            detail.session.queuedMessages = stored
            if let updatedAt {
                detail.session.updatedAt = ISODate.later(detail.session.updatedAt, updatedAt)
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
        cache.setArchivedSessions(archivedSessions)
    }
}
