import Foundation
import os

/// Cloud-specific workspace APIs layered cleanly beside `SessionRepository` so Spaces
/// and direct Cloud turn steering remain decoupled from local mode.
protocol CloudWorkspaceRepository: AppLibraryRepository {
    func listSpaces() async throws -> [CloudSpace]
    func createSpace(name: String, visibility: String) async throws -> CloudSpace
    func steerThread(id: String, text: String, mode: CloudSteerMode) async throws
    func rotateLoopWebhookSecret(id: String) async throws -> CloudLoopWebhookSecret
    func updateResourceTicket(_ ticket: AuthResourceTicket?)
}

final class CloudSessionRepository: CloudWorkspaceRepository {
    private struct InFlightTask<Value: Sendable>: Sendable {
        var token: UUID
        var task: Task<Value, Never>
    }

    private struct MutableState: Sendable {
        var capabilities: HealthResponse.Capabilities?
        var resourceTicket: AuthResourceTicket?
        var modelCatalog = CloudModelCatalogIndex()
        var serverHeadByThread: [String: Int] = [:]
        var statusByThread: [String: String] = [:]
        var runIDByThread: [String: String] = [:]
        var steers = CloudQueueSteers()
        var attachmentRelpathByID: [String: String] = [:]
        var runIDTasks: [String: InFlightTask<String>] = [:]
        var ticketRefresh: InFlightTask<String?>?
    }

    let client: APIClient

    var baseURL: String { client.baseURL }

    private let state: OSAllocatedUnfairLock<MutableState>

    init(
        client: APIClient,
        initialTicket: AuthResourceTicket? = nil,
        capabilities: HealthResponse.Capabilities? = nil
    ) {
        self.client = client
        self.state = OSAllocatedUnfairLock(initialState: MutableState(capabilities: capabilities, resourceTicket: initialTicket))
    }

    var capabilities: HealthResponse.Capabilities? { state.withLock { $0.capabilities } }

    func updateCapabilities(_ capabilities: HealthResponse.Capabilities?) {
        state.withLock { $0.capabilities = capabilities }
    }

    func updateResourceTicket(_ ticket: AuthResourceTicket?) {
        guard let ticket, !ticket.token.trimmed.isEmpty else { return }
        state.withLock { $0.resourceTicket = ticket }
    }

    // MARK: - Health, Auth & Models

    func health() async throws -> HealthResponse {
        let _: OKResponse = try await client.get("/healthz")
        return HealthResponse(ok: true, authRequired: true, capabilities: capabilities)
    }

    func authCheck() async throws -> AuthCheckResponse {
        let profile: CloudProfile = try await client.get("/v1/auth/me")
        updateResourceTicket(profile.resourceTicket)
        return AuthCheckResponse(ok: true, authKind: "oidc")
    }

    func agentSettings() async throws -> AgentSettings {
        let response: CloudModelsResponse = try await client.get("/v1/models")
        let mapped = CloudEventMapper.agentSettings(from: response.models ?? [])
        state.withLock { $0.modelCatalog = mapped.index }
        return mapped.settings
    }

    // MARK: - Projects & Filesystem (Cloud uses Spaces, not Mac folders)

    func projects() async throws -> [Project] {
        throw APIError.unsupported("Use Spaces to organise Cloud threads.")
    }

    func addProject(path: String) async throws -> Project {
        throw APIError.unsupported("Local projects aren't used in Cloud workspaces.")
    }

    func filesystemDirs(path: String) async throws -> FilesystemDirs {
        throw APIError.unsupported("Local folder browsing is unavailable on this server.")
    }

    // MARK: - Threads

    func listSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { !$0.effectiveArchived && !$0.isSourced }
            .map(CloudEventMapper.session(from:))
    }

    func listArchivedSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { $0.effectiveArchived && !$0.isSourced }
            .map(CloudEventMapper.session(from:))
    }

    func listFeed() async throws -> [FeedItem] {
        guard capabilities?.feed == true else {
            throw APIError.unsupported("The feed is unavailable on this server.")
        }
        let response: FeedResponse = try await client.get("/v1/feed")
        return response.items ?? []
    }

    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        let needle = query.trimmed.lowercased()
        guard !needle.isEmpty else { return [] }
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = (response.threads ?? []).filter { thread in
            guard !thread.isSourced else { return false }
            if !includeArchived && thread.effectiveArchived { return false }
            return thread.title.lowercased().contains(needle) || thread.id.lowercased().contains(needle)
        }
        let limited = limit > 0 ? Array(threads.prefix(limit)) : threads
        return limited.map { thread in
            let inferredAgent = CloudEventMapper.inferAgent(
                runtimeAgent: thread.parsedRuntimeRef?.agent,
                modelProfileID: thread.modelProfileID,
                provider: nil,
                model: thread.model
            )
            return ThreadSearchResult(
                threadID: thread.id,
                threadSlug: thread.id,
                threadTitle: thread.title.isEmpty ? nil : thread.title,
                threadStatus: CloudEventMapper.normalizeThreadStatus(thread.status),
                threadRuntime: "acp",
                threadAgent: inferredAgent,
                parentID: nil,
                archived: thread.effectiveArchived,
                messageSeq: nil,
                snippet: nil,
                hitCount: nil,
                updatedAt: thread.updatedAt,
                lastAttentionAt: thread.updatedAt
            )
        }
    }

    func prepareSessionCreation(_ request: CreateSessionRequest) throws -> SessionCreation {
        if request.openingTurn != nil {
            guard capabilities?.createWithInitialMessage == true else {
                throw APIError.unsupported("Opening turns are unavailable on this server.")
            }
            guard request.creationID?.nilIfEmpty != nil else { throw APIError.invalidResponse }
        }
        let resolvedModel = request.model?.trimmed.nilIfEmpty
        let profileID = state.withLock {
            $0.modelCatalog.resolveProfileID(
                agent: request.agent,
                modelProvider: request.modelProvider,
                model: resolvedModel
            )
        }
        let spaceID = request.spaceID?.trimmed.nilIfEmpty
        let body = CloudCreateThreadRequest(
            title: request.title,
            spaceID: spaceID,
            modelProfileID: profileID,
            model: resolvedModel,
            reasoningEffort: request.reasoningEffort?.trimmed.nilIfEmpty,
            initialMessage: request.openingTurn,
            idempotencyKey: request.creationID,
            clientMessageID: request.openingTurn == nil ? nil : request.creationID
        )
        return {
            let created: CloudThread = try await self.client.post("/v1/threads", body: body)
            guard body.initialMessage == nil || created.openingTurnID?.isEmpty == false else {
                throw APIError.invalidResponse
            }
            self.recordThreadState(created)
            return CloudEventMapper.session(from: created)
        }
    }

    func session(id: String) async throws -> JazSession {
        async let queue = loadQueue(id: id)
        var session = try await sessionRecord(id: id)
        show(try await queue, in: &session)
        return session
    }

    private func sessionRecord(id: String) async throws -> JazSession {
        let detail: CloudThreadDetailResponse = try await client.get(Self.threadPath(id))
        recordThreadState(detail.thread)
        return CloudEventMapper.session(from: detail.thread)
    }

    func sessionMessages(id: String) async throws -> SessionMessagesPayload {
        var payload: SessionMessagesPayload
        do {
            let path = capabilities?.pagination == true ? historyPath(id: id) : Self.threadPath(id, "messages")
            payload = try await client.get(path)
            payload = CloudEventMapper.normalizeMessagesPayload(payload)
        } catch let error as APIError where capabilities?.pagination != true && Self.isMissingRoute(error) {
            payload = try await legacySessionMessages(id: id)
        }
        recordPayloadState(payload, threadID: id)
        // The queue must include mutations already covered by the history cursor.
        show(try await loadQueue(id: id), in: &payload.session)
        return payload
    }

    private func historyPath(id: String, beforeSeq: Int? = nil) -> String {
        var query = [URLQueryItem(name: "limit", value: "200")]
        if let beforeSeq {
            query.append(URLQueryItem(name: "before_seq", value: String(beforeSeq)))
        }
        return Self.queryPath(Self.threadPath(id, "messages"), queryItems: query)
    }

    private func legacySessionMessages(id: String) async throws -> SessionMessagesPayload {
        let threadPath = Self.pathComponentPath(["v1", "threads", id])
        let detail: CloudThreadDetailResponse = try await client.get(threadPath)
        let events: [CloudSessionEvent]
        if let embedded = detail.events {
            events = embedded
        } else {
            let eventsPath = Self.queryPath(
                Self.pathComponentPath(["v1", "threads", id, "events"]),
                queryItems: [
                    URLQueryItem(name: "after_seq", value: "0"),
                    URLQueryItem(name: "once", value: "1"),
                ]
            )
            let raw = try await client.getData(eventsPath, accept: "text/event-stream")
            events = CloudEventMapper.parseSSEEvents(from: raw)
        }
        recordThreadState(detail.thread)
        return CloudEventMapper.projectSnapshot(thread: detail.thread, events: events)
    }

    func sessionMessages(id: String, before cursor: TranscriptHistoryCursor) async throws -> SessionMessagesPayload {
        guard capabilities?.pagination == true, let beforeSeq = cursor.beforeSeq else {
            throw APIError.unsupported("Earlier history is unavailable on this server.")
        }
        let page: SessionMessagesPayload = try await client.get(historyPath(id: id, beforeSeq: beforeSeq))
        return CloudEventMapper.normalizeMessagesPayload(page)
    }

    func setSessionArchived(id: String, archived: Bool) async throws -> JazSession {
        let _: CloudThreadUserState = try await client.put(
            Self.pathComponentPath(["v1", "threads", id, "user-state"]),
            body: CloudUserStateUpdateRequest(archived: archived)
        )
        var updated = try await session(id: id)
        updated.archived = archived
        return updated
    }

    func setSessionPinned(id: String, pinned: Bool) async throws -> JazSession {
        let _: CloudThreadUserState = try await client.put(
            Self.pathComponentPath(["v1", "threads", id, "user-state"]),
            body: CloudUserStateUpdateRequest(pinned: pinned)
        )
        var updated = try await session(id: id)
        updated.pinned = pinned
        return updated
    }

    func markThreadSeen(id: String) async throws -> JazSession {
        let lastSeq = state.withLock { $0.serverHeadByThread[id] ?? 0 }
        let _: CloudThreadUserState = try await client.put(
            Self.pathComponentPath(["v1", "threads", id, "user-state"]),
            body: CloudUserStateUpdateRequest(lastReadSeq: lastSeq)
        )
        var updated = try await session(id: id)
        updated.unread = false
        return updated
    }

    func cancelSession(id: String) async throws {
        let _: CloudCancelResponse = try await client.post(
            Self.pathComponentPath(["v1", "threads", id, "cancel"]),
            body: Optional<EmptyBody>.none
        )
        setStatus("interrupted", for: id)
    }

    private func loadQueue(id: String) async throws -> [QueuedMessage]? {
        guard capabilities?.queueMutations == true else { return nil }
        let response: CloudThreadQueue = try await client.get(Self.threadPath(id, "queue"))
        return response.prompts
    }

    /// Gives `session` the queue as Local shows it, with any steer still
    /// waiting for the running turn.
    private func show(_ queue: [QueuedMessage]?, in session: inout JazSession) {
        guard let queue else {
            session.queuedMessages = nil
            return
        }
        let shown = shownQueue(queue, threadID: session.id)
        session.queuedMessages = shown.queue
        session.pendingSteerMessage = session.pendingSteerMessage ?? shown.steer
    }

    private func shownQueue(_ queue: [QueuedMessage], threadID: String) -> (queue: [QueuedMessage], steer: QueuedMessage?) {
        state.withLock { state in
            state.steers.present(queue, in: threadID, running: state.statusByThread[threadID] == "running")
        }
    }

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> QueueMutationReceipt {
        if case let .append(message) = mutation {
            let request = turnRequest(
                text: message.text, attachmentIDs: message.attachmentIDs,
                sessionID: sessionID, requestID: message.clientRequestID ?? UUID().uuidString,
                contexts: message.contexts?.compactMap(MessageReply.init(context:))
            )
            let admission: CloudCreateTurnResponse = try await client.post(Self.threadPath(sessionID, "turns"), body: request)
            var waiting = message
            waiting.id = admission.turn.id
            waiting.clientRequestID = request.clientRequestID
            return .accepted(waiting: (admission.queued ?? (admission.turn.status == "queued")) ? waiting : nil)
        }

        guard capabilities?.queueMutations == true else {
            throw APIError.unsupported("Queue controls are unavailable on this server.")
        }
        let path = Self.threadPath(sessionID, "queue")
        if case let .steer(id) = mutation {
            try await client.send(path, method: "POST", body: mutation)
            // The running turn takes the queued turn after HTTP 202 and emits queue_updated.
            state.withLock { $0.steers.accept(id, in: sessionID) }
            return .session(try await session(id: sessionID))
        }
        let request = state.withLock { $0.steers.request(for: mutation, in: sessionID) }
        let response: CloudThreadQueue = try await client.post(path, body: request)
        return .queue(shownQueue(response.prompts, threadID: sessionID).queue)
    }

    func steerThread(id: String, text: String, mode: CloudSteerMode) async throws {
        let _: CloudSteerResponse = try await client.post(
            Self.pathComponentPath(["v1", "threads", id, "steer"]),
            body: CloudSteerRequest(text: text, mode: mode, clientRequestID: UUID().uuidString)
        )
        setStatus("running", for: id)
    }

    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate {
        try await client.setMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji, action: action)
    }

    func sendBackgroundMessage(sessionID: String, text: String) async throws {
        if capabilities?.queueMutations == true {
            let request = CloudCreateTurnRequest(text: text, clientRequestID: UUID().uuidString)
            let _: CloudCreateTurnResponse = try await client.post(Self.threadPath(sessionID, "turns"), body: request)
        } else {
            try await steerThread(id: sessionID, text: text, mode: .queue)
        }
    }

    func streamMessage(sessionID: String, request: SendMessageRequest) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let (startAfterSeq, currentlyRunning) = state.withLock { state in
            (state.serverHeadByThread[sessionID] ?? 0, state.statusByThread[sessionID] == "running")
        }
        let requestID = request.clientRequestID ?? UUID().uuidString
        let turn = turnRequest(
            text: request.message, attachmentIDs: request.attachmentIDs,
            sessionID: sessionID, requestID: requestID, contexts: request.contexts
        )
        let messageText = turn.text
        let client = self.client
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                do {
                    var reply: CloudReplyWindow
                    if currentlyRunning && turn.uploads == nil && turn.contexts == nil && self?.capabilities?.queueMutations != true {
                        let response: CloudSteerResponse = try await client.post(
                            Self.pathComponentPath(["v1", "threads", sessionID, "steer"]),
                            body: CloudSteerRequest(text: messageText, mode: .steer, clientRequestID: requestID)
                        )
                        reply = CloudReplyWindow(turn: response.turn, replayed: response.replayed == true, text: messageText)
                    } else {
                        let response: CloudCreateTurnResponse = try await client.post(
                            Self.pathComponentPath(["v1", "threads", sessionID, "turns"]),
                            body: turn
                        )
                        reply = CloudReplyWindow(turn: response.turn, replayed: response.replayed == true, text: messageText)
                    }
                    self?.setStatus("running", for: sessionID)
                    continuation.yield(AgentStreamEvent(type: "accepted"))
                    guard !reply.isOver else {
                        continuation.finish()
                        return
                    }

                    let eventsPath = Self.queryPath(
                        Self.pathComponentPath(["v1", "threads", sessionID, "events"]),
                        queryItems: [URLQueryItem(name: "after_seq", value: String(startAfterSeq))]
                    )
                    var tracker = CloudToolTracker()
                    for try await cloudEvent in client.streamGet(eventsPath, as: CloudSessionEvent.self) {
                        if Task.isCancelled { break }
                        self?.recordHead(cloudEvent.seq, for: sessionID)
                        guard reply.includes(cloudEvent) else { continue }
                        switch CloudEventMapper.projectAgentStreamEvent(cloudEvent, tracker: &tracker) {
                        case let .emit(mapped):
                            continuation.yield(mapped)
                        case .finish:
                            self?.setStatus(cloudEvent.type == "turn_interrupted" ? "interrupted" : "idle", for: sessionID)
                            continuation.finish()
                            return
                        case let .emitAndFinish(mapped):
                            self?.setStatus("error", for: sessionID)
                            continuation.yield(mapped)
                            continuation.finish()
                            return
                        case .ignore:
                            continue
                        }
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func streamEvents(sessionID: String, afterSeq: Int?) -> AsyncThrowingStream<SessionEvent, Error> {
        var queryItems = [URLQueryItem(name: "format", value: "session")]
        if let afterSeq {
            queryItems.append(URLQueryItem(name: "after_seq", value: String(afterSeq)))
        }
        let basePath = Self.threadPath(sessionID, "events")
        let path = Self.queryPath(basePath, queryItems: queryItems)
        let client = self.client
        let replay = capabilities?.sseResume == true
            ? SSEReplay<SessionEvent>(afterSeq: afterSeq ?? 0, sequence: { $0.seq }) : nil
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                do {
                    let stream = client.streamGet(path, as: SessionEvent.self, replay: replay)
                    for try await rawEvent in stream {
                        if Task.isCancelled { break }
                        if let seq = rawEvent.seq {
                            self?.recordHead(seq, for: sessionID)
                        }
                        if rawEvent.type == "user_message" {
                            self?.setStatus("running", for: sessionID)
                        } else if let state = rawEvent.acp?.state.trimmed, !state.isEmpty {
                            self?.setStatus(CloudEventMapper.normalizeThreadStatus(state), for: sessionID)
                        }
                        continuation.yield(CloudEventMapper.normalizeStreamedSessionEvent(rawEvent, threadID: sessionID))
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Unified Projects & Chat Filing

    private var projectsAPI: ProjectsAPI { ProjectsAPI(client: client) }

    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult {
        ProjectListResult(projects: try await projectsAPI.list(archived: archived), isLegacyFallback: false)
    }

    func unifiedProject(id: String) async throws -> JazProject {
        try await projectsAPI.get(id: id)
    }

    func createUnifiedProject(_ request: ProjectCreateRequest) async throws -> JazProject {
        try await projectsAPI.create(request)
    }

    func updateUnifiedProject(id: String, patch: ProjectPatchRequest) async throws -> JazProject {
        try await projectsAPI.update(id: id, patch: patch)
    }

    func deleteUnifiedProject(id: String) async throws {
        try await projectsAPI.delete(id: id)
    }

    func projectDocument(projectID: String, kind: ProjectDocumentKind) async throws -> ProjectDocument {
        try await projectsAPI.document(projectID: projectID, kind: kind)
    }

    func saveProjectDocument(
        projectID: String,
        kind: ProjectDocumentKind,
        content: String,
        expectedVersion: String
    ) async throws -> ProjectDocumentSaveOutcome {
        try await projectsAPI.saveDocument(
            projectID: projectID,
            kind: kind,
            content: content,
            expectedVersion: expectedVersion
        )
    }

    func listProjectFiles(projectID: String, path: String) async throws -> [ProjectFileEntry] {
        try await projectsAPI.listFiles(projectID: projectID, path: path)
    }

    func downloadProjectFile(projectID: String, path: String) async throws -> Data {
        try await projectsAPI.downloadFile(projectID: projectID, path: path)
    }

    func uploadProjectFile(projectID: String, path: String, data: Data, contentType: String) async throws -> ProjectFileEntry {
        try await projectsAPI.uploadFile(projectID: projectID, path: path, data: data, contentType: contentType)
    }

    func createProjectDirectory(projectID: String, path: String) async throws -> ProjectFileEntry {
        try await projectsAPI.createDirectory(projectID: projectID, path: path)
    }

    func renameProjectFile(projectID: String, oldPath: String, newPath: String) async throws -> ProjectFileEntry {
        try await projectsAPI.renameFile(projectID: projectID, oldPath: oldPath, newPath: newPath)
    }

    func deleteProjectFile(projectID: String, path: String) async throws {
        try await projectsAPI.deleteFile(projectID: projectID, path: path)
    }

    func listOrgMembers() async throws -> [CloudOrgMember] {
        try await projectsAPI.listOrgMembers()
    }

    func moveSession(id: String, toSpaceID spaceID: String?) async throws -> JazSession {
        let updated: CloudThread = try await client.patch(
            Self.threadPath(id),
            body: ThreadSpacePatchRequest(spaceID: spaceID?.trimmed ?? "")
        )
        recordThreadState(updated)
        return CloudEventMapper.session(from: updated)
    }

    func listSpaces() async throws -> [CloudSpace] {
        try await projectsAPI.list(archived: false)
    }

    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        try await projectsAPI.create(ProjectCreateRequest(name: name, visibility: visibility))
    }

    var publishedApps: PublishedAppsAPI { PublishedAppsAPI(client: client) }

    /// Every published app. A Cloud from before boards were apps keeps them
    /// on their own route.
    func listApps() async throws -> [PublishedApp] {
        let apps = try await publishedApps.list()
        if apps.contains(where: \.isBoard) {
            return apps
        }
        guard try await !keepsBoardsAsApps() else { return apps }
        do {
            let response: LegacyCloudBoardsResponse = try await client.get("/v1/boards")
            return apps + (response.boards ?? []).map(\.app)
        } catch let error as APIError where Self.isMissingBoardRoute(error) {
            return apps
        }
    }

    /// Whether this Cloud keeps boards as apps. One from before answers
    /// that it knows no such kind.
    private func keepsBoardsAsApps() async throws -> Bool {
        do {
            _ = try await publishedApps.list(kind: .board)
            return true
        } catch APIError.http(status: 400, message: "kind must be artifact or document") {
            return false
        } catch let error as APIError where Self.isMissingBoardRoute(error) {
            return false
        }
    }

    func boardDetail(id: String) async throws -> BoardView {
        async let metadata = publishedApps.app(id: id)
        let layout: BoardLayout
        do {
            layout = try await publishedApps.boardLayout(id: id)
        } catch let error as APIError where Self.isMissingBoardRoute(error) {
            let legacy: LegacyCloudBoardDetail = try await client.get(Self.pathComponentPath(["v1", "boards", id]))
            return legacy.view
        }
        let app = try await metadata
        guard app.isBoard, app.id == id else { throw APIError.invalidResponse }
        return BoardView(app: app, layout: layout)
    }

    func createBoard(name: String, visibility: String = "private") async throws -> PublishedApp {
        struct LegacyRequest: Encodable {
            var name: String
            var visibility: String
        }

        // Resolve compatibility with a read before choosing a write route.
        if try await !keepsBoardsAsApps() {
            let board: LegacyCloudBoard = try await client.post("/v1/boards", body: LegacyRequest(name: name, visibility: visibility))
            return board.app
        }
        return try await publishedApps.createBoard(name: name, visibility: visibility)
    }

    private static func isMissingBoardRoute(_ error: APIError) -> Bool {
        isMissingRoute(error)
    }

    private static func isMissingRoute(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
    }

    func appContent(_ source: AppContentSource) async throws -> AppContent {
        switch source {
        case let .app(id, version):
            return try await publishedApps.content(id: id, version: version)
        case let .legacyWidget(id, version):
            return .html(try await widgetContentHTML(id: id, version: version))
        }
    }

    private func widgetContentHTML(id: String, version: Int) async throws -> String {
        let ticket = await ensureFreshResourceTicket()
        do {
            return try await fetchWidgetHTML(id: id, version: version, ticket: ticket)
        } catch let APIError.http(status, _) where status == 401 {
            let refreshed = await refreshResourceTicket(replacing: ticket)
            guard refreshed != ticket else {
                throw APIError.http(status: 401, message: "Widget authorization expired.")
            }
            return try await fetchWidgetHTML(id: id, version: version, ticket: refreshed)
        }
    }

    private func fetchWidgetHTML(id: String, version: Int, ticket: String?) async throws -> String {
        var queryItems = [URLQueryItem(name: "version", value: String(version))]
        if let ticket, !ticket.isEmpty {
            queryItems.append(URLQueryItem(name: "ticket", value: ticket))
        }
        let basePath = Self.pathComponentPath(["v1", "widgets", id, "content"])
        let path = Self.queryPath(basePath, queryItems: queryItems)
        let data = try await client.getData(path, accept: "text/html")
        return String(decoding: data, as: UTF8.self)
    }

    func ensureFreshResourceTicket() async -> String? {
        if let ticket = state.withLock({ $0.resourceTicket }), ticket.isFresh() {
            return ticket.token
        }
        return await refreshResourceTicket(replacing: nil)
    }

    func refreshResourceTicket(replacing staleToken: String? = nil) async -> String? {
        enum Lookup {
            case cached(String)
            case task(Task<String?, Never>)
        }

        let client = self.client
        let lookup: Lookup = state.withLock { state in
            if let staleToken,
               let current = state.resourceTicket,
               current.isFresh(),
               current.token != staleToken {
                return .cached(current.token)
            }
            if let existing = state.ticketRefresh {
                return .task(existing.task)
            }
            let token = UUID()
            let task = Task<String?, Never> { [weak self] in
                defer {
                    self?.state.withLock { state in
                        if state.ticketRefresh?.token == token {
                            state.ticketRefresh = nil
                        }
                    }
                }
                guard let profile: CloudProfile = try? await client.get("/v1/auth/me"),
                      let ticket = profile.resourceTicket,
                      !ticket.token.trimmed.isEmpty
                else { return nil }
                self?.state.withLock { $0.resourceTicket = ticket }
                return ticket.token
            }
            state.ticketRefresh = InFlightTask(token: token, task: task)
            return .task(task)
        }

        switch lookup {
        case let .cached(token):
            return token
        case let .task(task):
            return await task.value
        }
    }

    // MARK: - Bots & Loops

    func listBots() async throws -> [Bot] {
        let response: BotsResponse = try await client.get("/v1/bots")
        return response.bots ?? []
    }

    func createBot(_ request: CreateBotRequest) async throws -> Bot {
        try await client.post("/v1/bots", body: request)
    }

    func createBotGroup(_ request: CreateBotGroupRequest) async throws -> Bot {
        try await client.post("/v1/bots/groups", body: request)
    }

    func updateBot(id: String, patch: BotPatch) async throws -> Bot {
        try await client.patch(Self.pathComponentPath(["v1", "bots", id]), body: patch)
    }

    func setBotPins(ids: [String]) async throws {
        try await client.send("/v1/bots/pins", method: "PUT", body: BotPinsRequest(ids: ids))
    }

    func deleteBot(id: String) async throws {
        try await client.send(Self.pathComponentPath(["v1", "bots", id]), method: "DELETE", body: Optional<EmptyBody>.none)
    }

    func postGroupMessage(groupID: String, request: GroupMessageRequest) async throws {
        try await client.send(Self.pathComponentPath(["v1", "bots", groupID, "messages"]), method: "POST", body: request)
    }

    func botRoutines(botID: String) async throws -> [BotRoutine] {
        let response: BotRoutinesResponse = try await client.get(Self.queryPath(
            "/v1/loops",
            queryItems: [URLQueryItem(name: "bot_id", value: botID)]
        ))
        return response.loops ?? []
    }

    func setRoutineStatus(id: String, status: String) async throws {
        try await client.send(Self.pathComponentPath(["v1", "loops", id]), method: "PATCH", body: RoutineStatusRequest(status: status))
    }

    func runRoutine(id: String) async throws {
        try await client.send(Self.pathComponentPath(["v1", "loops", id, "run"]), method: "POST", body: Optional<EmptyBody>.none)
    }

    func deleteRoutine(id: String) async throws {
        try await client.send(Self.pathComponentPath(["v1", "loops", id]), method: "DELETE", body: Optional<EmptyBody>.none)
    }

    func routineRuns(id: String) async throws -> [RoutineRun] {
        let response: RoutineDetailResponse = try await client.get(Self.pathComponentPath(["v1", "loops", id, "runs"]))
        return response.runs ?? []
    }

    func rotateLoopWebhookSecret(id: String) async throws -> CloudLoopWebhookSecret {
        try await client.post(
            Self.pathComponentPath(["v1", "loops", id, "webhook-secret"]),
            body: Optional<EmptyBody>.none
        )
    }

    func botActivity(botID: String) async throws -> BotActivityResponse {
        var activity: BotActivityResponse = try await client.get(Self.pathComponentPath(["v1", "bots", botID, "activity"]))
        activity.items = activity.items?.filter { $0.kind != .commitment }
        return activity
    }

    func botSideChats(botID: String) async throws -> [JazSession] {
        []
    }

    var botFiles: BotFilesAPI { BotFilesAPI(client: client) }

    // MARK: - Skills, Plugins, MCP & Unsupported Local Endpoints

    func skills() async throws -> [SkillInfo] {
        let response: SkillsResponse = try await client.get("/v1/skills")
        return (response.skills ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var mcpApps: MCPAppsAPI { MCPAppsAPI(client: client) }

    func mcpEntrypoints() async throws -> [MCPEntrypoint] {
        do {
            return try await mcpApps.entrypoints()
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func mcpAppHTML(serverID: String, tool: String) async throws -> String {
        try await mcpApps.appHTML(serverID: serverID, tool: tool)
    }

    func callMCPAppTool(serverID: String, request: Data) async throws -> Data {
        try await mcpApps.callTool(serverID: serverID, request: request)
    }

    func plugins() async throws -> [Plugin] {
        throw APIError.unsupported("Plugin pages are unavailable on this server.")
    }

    func pluginPage(name: String) async throws -> PluginPage {
        throw APIError.unsupported("Plugin pages are not available in Cloud mode on iOS.")
    }

    func sessionPluginViews(sessionID: String) async throws -> [PluginView] {
        throw APIError.unsupported("Plugin views are unavailable on this server.")
    }

    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView {
        throw APIError.unsupported("Plugin views are not available in Cloud mode on iOS.")
    }

    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue {
        throw APIError.unsupported("Plugin views are unavailable on this server.")
    }

    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws {
        throw APIError.unsupported("Plugin views are unavailable on this server.")
    }

    func repoInfo(sessionID: String) async throws -> RepoInfo {
        try await repoRead(sessionID, "repo")
    }

    func repoChanges(sessionID: String, repo: String?) async throws -> RepoChanges {
        let query = repo.map { [URLQueryItem(name: "repo", value: $0)] } ?? []
        return try await repoRead(sessionID, "repo", "changes", query: query)
    }

    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?, repo: String?) async throws -> RepoFilePatch {
        var query = [URLQueryItem(name: "path", value: file.path)]
        if let repo { query.append(URLQueryItem(name: "repo", value: repo)) }
        if let oldPath = file.oldPath { query.append(URLQueryItem(name: "old_path", value: oldPath)) }
        if let base = base?.nilIfEmpty { query.append(URLQueryItem(name: "base", value: base)) }
        if file.status == "untracked" || file.status == "?" { query.append(URLQueryItem(name: "untracked", value: "1")) }
        return try await repoRead(sessionID, "repo", "diff", query: query)
    }

    private func repoRead<Value: Decodable>(_ id: String, _ suffix: String..., query: [URLQueryItem] = []) async throws -> Value {
        guard capabilities?.gitDiff == true else {
            throw APIError.unsupported("Git changes are unavailable on this server.")
        }
        let path = Self.pathComponentPath(["v1", "threads", id] + suffix)
        return try await client.get(Self.queryPath(path, queryItems: query))
    }

    func pushRepoBranch(sessionID: String) async throws -> RepoInfo {
        throw APIError.unsupported("Git actions aren't available on Cloud threads.")
    }

    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo {
        throw APIError.unsupported("Git actions aren't available on Cloud threads.")
    }

    func mergeRepo(sessionID: String) async throws -> RepoMergeResult {
        throw APIError.unsupported("Git actions aren't available on Cloud threads.")
    }

    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo {
        throw APIError.unsupported("Git actions aren't available on Cloud threads.")
    }

    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo {
        throw APIError.unsupported("Git actions aren't available on Cloud threads.")
    }

    func previewURL(for url: URL) async throws -> URL {
        url
    }

    func workspaceFiles(path: String) async throws -> WorkspaceFileIndex {
        throw APIError.unsupported("Local workspace indexing is unavailable on this server.")
    }

    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws {
        let text = request.text?.trimmed ?? ""
        guard !text.isEmpty, request.requestID == nil, request.optionID == nil, request.answers == nil else {
            throw APIError.unsupported("This server only accepts text replies to an active turn.")
        }
        try await steerThread(id: sessionID, text: text, mode: .steer)
    }

    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask {
        throw APIError.unsupported("Interactive terminals aren't available on Cloud threads.")
    }

    // MARK: - Helpers

    func resolveRunID(for threadID: String) async -> String {
        enum Lookup {
            case cached(String)
            case task(Task<String, Never>)
        }

        let client = self.client
        let lookup: Lookup = state.withLock { state in
            if let cached = state.runIDByThread[threadID] {
                return .cached(cached)
            }
            if let existing = state.runIDTasks[threadID] {
                return .task(existing.task)
            }
            let token = UUID()
            let task = Task<String, Never> { [weak self] in
                defer {
                    self?.state.withLock { state in
                        if state.runIDTasks[threadID]?.token == token {
                            state.runIDTasks.removeValue(forKey: threadID)
                        }
                    }
                }
                if let detail: CloudThreadDetailResponse = try? await client.get(Self.pathComponentPath(["v1", "threads", threadID])) {
                    self?.recordThreadState(detail.thread)
                    return detail.thread.runID?.trimmed.nilIfEmpty ?? detail.thread.id
                }
                return threadID
            }
            state.runIDTasks[threadID] = InFlightTask(token: token, task: task)
            return .task(task)
        }

        switch lookup {
        case let .cached(runID):
            return runID
        case let .task(task):
            return await task.value
        }
    }

    func recordAttachmentRelpath(_ relpath: String, for sessionID: String, attachmentID: String) {
        let key = Self.attachmentKey(sessionID: sessionID, attachmentID: attachmentID)
        state.withLock { $0.attachmentRelpathByID[key] = relpath }
    }

    func attachmentRelpath(for sessionID: String, attachmentID: String) -> String? {
        let key = Self.attachmentKey(sessionID: sessionID, attachmentID: attachmentID)
        return state.withLock { $0.attachmentRelpathByID[key] }
    }

    private func effectivePromptText(_ rawText: String, attachmentIDs: [String]?, sessionID: String) -> String {
        let trimmed = rawText.trimmed
        if !trimmed.isEmpty {
            return trimmed
        }
        guard let ids = attachmentIDs, !ids.isEmpty else {
            return ""
        }
        let paths = state.withLock { state in
            ids.compactMap { state.attachmentRelpathByID[Self.attachmentKey(sessionID: sessionID, attachmentID: $0)] }
        }
        return CloudAttachmentNote.text(fileCount: ids.count, paths: paths)
    }

    private static func attachmentKey(sessionID: String, attachmentID: String) -> String {
        "\(sessionID)|\(attachmentID)"
    }

    private func turnRequest(
        text: String, attachmentIDs: [String]?, sessionID: String, requestID: String, contexts: [MessageReply]?
    ) -> CloudCreateTurnRequest {
        let uploads = (attachmentIDs ?? []).map(\.trimmed).filter { !$0.isEmpty }.map { id in
            let path = attachmentRelpath(for: sessionID, attachmentID: id)
            return CloudTurnUploadInput(id: id, path: path, name: path?.split(separator: "/").last.map(String.init))
        }
        return CloudCreateTurnRequest(
            text: effectivePromptText(text, attachmentIDs: attachmentIDs, sessionID: sessionID),
            clientRequestID: requestID,
            uploads: uploads.isEmpty ? nil : uploads,
            contexts: contexts
        )
    }

    static func threadPath(_ id: String, _ suffix: String...) -> String {
        pathComponentPath(["v1", "threads", id] + suffix)
    }

    private func recordPayloadState(_ payload: SessionMessagesPayload, threadID: String) {
        let resolvedRunID = payload.session.runID?.trimmed.nilIfEmpty
        state.withLock { state in
            state.statusByThread[threadID] = CloudEventMapper.normalizeThreadStatus(payload.session.status)
            if let resolvedRunID {
                state.runIDByThread[threadID] = resolvedRunID
            } else if state.runIDByThread[threadID] == nil {
                state.runIDByThread[threadID] = threadID
            }
            if let seq = payload.serverHead ?? payload.checkpoint, seq > (state.serverHeadByThread[threadID] ?? 0) {
                state.serverHeadByThread[threadID] = seq
            }
            let effectiveRunID = resolvedRunID ?? state.runIDByThread[threadID]
            for message in payload.messages ?? [] {
                for block in message.blocks where block.type == "attachment" {
                    guard let attachmentID = block.id?.trimmed.nilIfEmpty else { continue }
                    let candidate = block.uri?.trimmed.nilIfEmpty ?? block.serverPath?.trimmed.nilIfEmpty
                    guard let candidate,
                          let relpath = try? CloudRunFilePath.normalizeRelpath(candidate, runID: effectiveRunID)
                    else { continue }
                    state.attachmentRelpathByID[Self.attachmentKey(sessionID: threadID, attachmentID: attachmentID)] = relpath
                }
            }
        }
    }

    private func recordThreadStates(_ threads: [CloudThread]) {
        state.withLock { state in
            for thread in threads {
                state.statusByThread[thread.id] = CloudEventMapper.normalizeThreadStatus(thread.status)
                state.runIDByThread[thread.id] = thread.runID?.trimmed.nilIfEmpty ?? thread.id
                if let seq = thread.effectiveLastSeq, seq > (state.serverHeadByThread[thread.id] ?? 0) {
                    state.serverHeadByThread[thread.id] = seq
                }
            }
        }
    }

    private func recordThreadState(_ thread: CloudThread) {
        recordThreadStates([thread])
    }

    private func recordHead(_ seq: Int, for threadID: String) {
        state.withLock { state in
            if seq > (state.serverHeadByThread[threadID] ?? 0) {
                state.serverHeadByThread[threadID] = seq
            }
        }
    }

    private func setStatus(_ status: String, for threadID: String) {
        state.withLock { $0.statusByThread[threadID] = status }
    }

    private func threadStatus(for threadID: String) -> String? {
        state.withLock { $0.statusByThread[threadID] }
    }
}
