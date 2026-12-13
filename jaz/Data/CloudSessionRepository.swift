import Foundation
import os

protocol CloudWorkspaceRepository: AppLibraryRepository {
    func listSpaces() async throws -> [CloudSpace]
    func createSpace(name: String, visibility: String) async throws -> CloudSpace
    func listEnvironments(spaceID: String?) async throws -> [CloudEnvironment]
    func listMachines() async throws -> [CloudMachine]
    func listGitHubRepos(query: String?, includePersonal: Bool) async throws -> CloudGitHubReposResult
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
        var runIDByThread: [String: String] = [:]
        var attachmentRelpathByID: [String: String] = [:]
        var runIDTasks: [String: InFlightTask<String>] = [:]
        var ticketRefresh: InFlightTask<String?>?
    }

    let client: APIClient
    var swarmAPI: SwarmAPI? { SwarmAPI(client: client) }

    var baseURL: String { client.baseURL }
    var supportsQueueMutations: Bool { capabilities?.queueMutations == true }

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
        let mapped = CloudModelMapping.agentSettings(from: response.models ?? [])
        state.withLock { $0.modelCatalog = mapped.index }
        return mapped.settings
    }

    // MARK: - Legacy Projects Route (Cloud uses canonical Projects via ProjectsAPI)

    func projects() async throws -> [Project] {
        throw APIError.unsupported("Use Projects to organise Cloud chats.")
    }

    // MARK: - Threads

    func listSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { !$0.effectiveArchived && !$0.isSourced }
            .map(CloudModelMapping.session(from:))
    }

    func listArchivedSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { $0.effectiveArchived && !$0.isSourced }
            .map(CloudModelMapping.session(from:))
    }

    func listFeed() async throws -> [FeedItem] {
        guard capabilities?.feed == true else {
            throw APIError.unsupported("The feed is unavailable on this server.")
        }
        let response: FeedResponse = try await client.get("/v1/feed")
        return response.items ?? []
    }

    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        let trimmed = query.trimmed
        guard !trimmed.isEmpty else { return [] }
        if capabilities?.threadSearch == true {
            var queryItems = [URLQueryItem(name: "q", value: trimmed)]
            if limit > 0 {
                queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
            }
            if includeArchived {
                queryItems.append(URLQueryItem(name: "include_archived", value: "true"))
            }
            do {
                let response: ThreadSearchResponse = try await client.get(
                    Self.queryPath("/v1/search/threads", queryItems: queryItems)
                )
                return (response.results ?? []).map { result in
                    var normalized = result
                    if let status = result.threadStatus {
                        normalized.threadStatus = CloudModelMapping.normalizeThreadStatus(status)
                    }
                    return normalized
                }
            } catch let error as APIError where Self.isMissingRoute(error) {
                // Fall back to client-side filtering on older Cloud servers without /v1/search/threads.
            }
        }
        return try await searchSessionsFallback(needle: trimmed.lowercased(), limit: limit, includeArchived: includeArchived)
    }

    private func searchSessionsFallback(needle: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = (response.threads ?? []).filter { thread in
            guard !thread.isSourced else { return false }
            if !includeArchived && thread.effectiveArchived { return false }
            return thread.title.lowercased().contains(needle) || thread.id.lowercased().contains(needle)
        }
        let limited = limit > 0 ? Array(threads.prefix(limit)) : threads
        return limited.map { thread in
            let inferredAgent = CloudModelMapping.inferAgent(
                runtimeAgent: thread.runtimeRef?.agent,
                modelProfileID: thread.modelProfileID,
                provider: nil,
                model: thread.model
            )
            return ThreadSearchResult(
                threadID: thread.id,
                threadSlug: thread.id,
                threadTitle: thread.title.isEmpty ? nil : thread.title,
                threadStatus: CloudModelMapping.normalizeThreadStatus(thread.status),
                threadRuntime: "acp",
                threadAgent: inferredAgent,
                spaceID: thread.spaceID,
                parentID: thread.parentThreadID,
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
        let requestedModel = request.model?.trimmed.nilIfEmpty
        let resolved = state.withLock { state -> (profileID: String?, agent: String?, model: String?) in
            let profileID = state.modelCatalog.resolveProfileID(
                agent: request.agent,
                modelProvider: request.modelProvider,
                model: requestedModel
            )
            let model = requestedModel ?? profileID.flatMap { state.modelCatalog.defaultModel(forProfileID: $0) }
            let agent = profileID.flatMap { state.modelCatalog.canonicalAgent(forProfileID: $0) }
                ?? (profileID == nil ? request.agent?.trimmed.nilIfEmpty : nil)
            return (profileID, agent, model)
        }
        let spaceID = request.spaceID?.trimmed.nilIfEmpty
        let body = CloudCreateThreadRequest(
            title: request.title,
            spaceID: spaceID,
            agent: resolved.agent,
            modelProfileID: resolved.profileID,
            model: resolved.model,
            reasoningEffort: request.reasoningEffort?.trimmed.nilIfEmpty,
            environmentID: request.environmentID?.trimmed.nilIfEmpty,
            gitRepos: request.gitRepos?.isEmpty == false ? request.gitRepos : nil,
            executorTarget: request.executorTarget?.trimmed.nilIfEmpty,
            deviceGrantID: request.deviceGrantID?.trimmed.nilIfEmpty,
            personalSourcesEnabled: request.personalSourcesEnabled,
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
            return CloudModelMapping.session(from: created)
        }
    }

    func session(id: String) async throws -> JazSession {
        guard supportsQueueMutations else { return try await sessionRecord(id: id) }
        async let queue = loadQueue(id: id)
        var session = try await sessionRecord(id: id)
        session.apply(try await queue)
        return session
    }

    private func sessionRecord(id: String) async throws -> JazSession {
        let detail: CloudThreadDetailResponse = try await client.get(Self.threadPath(id))
        recordThreadState(detail.thread)
        return CloudModelMapping.session(from: detail.thread)
    }

    func sessionMessages(id: String) async throws -> SessionMessagesPayload {
        switch try await sessionMessagesConditional(id: id, ifNoneMatch: nil) {
        case let .modified(payload, _):
            return payload
        case .notModified:
            throw APIError.invalidResponse
        }
    }

    func historyPath(id: String, before cursor: TranscriptHistoryCursor? = nil) -> String {
        var query = [URLQueryItem(name: "limit", value: "200")]
        if let cursor, let beforeSeq = cursor.beforeSeq {
            query.append(URLQueryItem(name: "before_seq", value: String(beforeSeq)))
            query.append(URLQueryItem(name: "history_revision", value: String(cursor.historyRevision)))
        }
        return Self.queryPath(Self.threadPath(id, "messages"), queryItems: query)
    }

    func sessionMessages(id: String, before cursor: TranscriptHistoryCursor) async throws -> SessionMessagesPayload {
        guard capabilities?.pagination == true, cursor.beforeSeq != nil else {
            throw APIError.unsupported("Earlier history is unavailable on this server.")
        }
        let page: SessionMessagesPayload = try await client.get(historyPath(id: id, before: cursor))
        return page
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
    }

    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate {
        try await client.setMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji, action: action)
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
                        continuation.yield(rawEvent)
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

    var projectsAPI: ProjectsAPI { ProjectsAPI(client: client) }

    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult {
        ProjectListResult(projects: try await projectsAPI.list(archived: archived), isLegacyFallback: false)
    }

    func moveSession(id: String, toSpaceID spaceID: String?) async throws -> JazSession {
        let updated: CloudThread = try await client.patch(
            Self.threadPath(id),
            body: ThreadSpacePatchRequest(spaceID: spaceID?.trimmed ?? "")
        )
        recordThreadState(updated)
        return CloudModelMapping.session(from: updated)
    }

    func listSpaces() async throws -> [CloudSpace] {
        try await projectsAPI.list(archived: false)
    }

    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        try await projectsAPI.create(ProjectCreateRequest(name: name, visibility: visibility))
    }

    var publishedApps: PublishedAppsAPI { PublishedAppsAPI(client: client) }

    static func isMissingRoute(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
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
        let body = SteerTurn(
            clientRequestID: UUID().uuidString, mode: "steer", planRequested: request.planRequested, text: text
        )
        try await client.send(Self.threadPath(sessionID, "steer"), method: "POST", body: body)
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

    private static func attachmentKey(sessionID: String, attachmentID: String) -> String {
        "\(sessionID)|\(attachmentID)"
    }

    func recordPayloadState(_ payload: SessionMessagesPayload, threadID: String) {
        let resolvedRunID = payload.session.runID?.trimmed.nilIfEmpty
        state.withLock { state in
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
}
