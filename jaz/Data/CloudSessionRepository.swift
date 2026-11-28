import Foundation
import os

/// Cloud-specific workspace APIs layered cleanly beside `SessionRepository` so Spaces,
/// Boards, Live Widgets, and direct Cloud turn steering remain decoupled from local mode.
protocol CloudWorkspaceRepository: SessionRepository {
    func listSpaces() async throws -> [CloudSpace]
    func createSpace(name: String, visibility: String) async throws -> CloudSpace
    func listBoards() async throws -> [CloudApp]
    func boardDetail(id: String) async throws -> CloudBoardView
    func createBoard(name: String, visibility: String) async throws -> CloudApp
    func listApps() async throws -> CloudAppList
    func boardTileContent(_ source: CloudBoardTile.ContentSource) async throws -> CloudBoardTileContent
    func steerThread(id: String, text: String, mode: CloudSteerMode) async throws
    func rotateLoopWebhookSecret(id: String) async throws -> CloudLoopWebhookSecret
    func updateResourceTicket(_ ticket: AuthResourceTicket?)
}

final class CloudSessionRepository: CloudWorkspaceRepository {
    private enum BoardAPI: Sendable {
        case apps
        case legacy
    }

    private struct InFlightTask<Value: Sendable>: Sendable {
        var token: UUID
        var task: Task<Value, Never>
    }

    private struct MutableState: Sendable {
        var boardAPI: BoardAPI?
        var resourceTicket: AuthResourceTicket?
        var profileByModel: [String: String] = [:]
        var latestSeqByThread: [String: Int] = [:]
        var statusByThread: [String: String] = [:]
        var runIDByThread: [String: String] = [:]
        var attachmentRelpathByID: [String: String] = [:]
        var runIDTasks: [String: InFlightTask<String>] = [:]
        var ticketRefresh: InFlightTask<String?>?
    }

    let client: APIClient

    var baseURL: String { client.baseURL }

    private let state: OSAllocatedUnfairLock<MutableState>

    init(client: APIClient, initialTicket: AuthResourceTicket? = nil) {
        self.client = client
        self.state = OSAllocatedUnfairLock(initialState: MutableState(resourceTicket: initialTicket))
    }

    func updateResourceTicket(_ ticket: AuthResourceTicket?) {
        guard let ticket, !ticket.token.trimmed.isEmpty else { return }
        state.withLock { $0.resourceTicket = ticket }
    }

    // MARK: - Health, Auth & Models

    func health() async throws -> HealthResponse {
        let _: OKResponse = try await client.get("/healthz")
        return HealthResponse(ok: true, authRequired: true, capabilities: nil)
    }

    func authCheck() async throws -> AuthCheckResponse {
        let profile: CloudProfile = try await client.get("/v1/auth/me")
        updateResourceTicket(profile.resourceTicket)
        return AuthCheckResponse(ok: true, authKind: "oidc")
    }

    func agentSettings() async throws -> AgentSettings {
        let response: CloudModelsResponse = try await client.get("/v1/models")
        let mapped = CloudEventMapper.agentSettings(from: response.models ?? [])
        state.withLock { $0.profileByModel = mapped.profileByModel }
        return mapped.settings
    }

    // MARK: - Projects & Filesystem (Cloud uses Spaces, not Mac folders)

    func projects() async throws -> [Project] {
        []
    }

    func addProject(path: String) async throws -> Project {
        throw APIError.http(status: 501, message: "Local projects aren't used in Cloud workspaces.")
    }

    func filesystemDirs(path: String) async throws -> FilesystemDirs {
        FilesystemDirs(path: path, parent: "", git: false, dirs: [])
    }

    // MARK: - Threads

    func listSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { !$0.effectiveArchived && !$0.isBotThread }
            .map(CloudEventMapper.session(from:))
    }

    func listArchivedSessions() async throws -> [JazSession] {
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = response.threads ?? []
        recordThreadStates(threads)
        return threads
            .filter { $0.effectiveArchived && !$0.isBotThread }
            .map(CloudEventMapper.session(from:))
    }

    func listFeed() async throws -> [FeedItem] {
        []
    }

    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        let needle = query.trimmed.lowercased()
        guard !needle.isEmpty else { return [] }
        let response: CloudThreadsResponse = try await client.get("/v1/threads")
        let threads = (response.threads ?? []).filter { thread in
            guard !thread.isBotThread else { return false }
            if !includeArchived && thread.effectiveArchived { return false }
            return thread.title.lowercased().contains(needle) || thread.id.lowercased().contains(needle)
        }
        let limited = limit > 0 ? Array(threads.prefix(limit)) : threads
        return limited.map { thread in
            ThreadSearchResult(
                threadID: thread.id,
                threadSlug: thread.id,
                threadTitle: thread.title.isEmpty ? nil : thread.title,
                threadStatus: CloudEventMapper.normalizeThreadStatus(thread.status),
                threadRuntime: "acp",
                threadAgent: "codex",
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

    func createSession(_ request: CreateSessionRequest) async throws -> JazSession {
        let model = request.model?.trimmed
        let resolvedModel = model?.isEmpty == false ? model : nil
        let mappedProfile = resolvedModel.flatMap { modelID in
            state.withLock { $0.profileByModel[modelID] }
        }
        let profileID = mappedProfile ?? request.modelProvider?.trimmed
        let spaceID = request.spaceID?.trimmed
        let body = CloudCreateThreadRequest(
            title: request.title,
            spaceID: spaceID?.isEmpty == false ? spaceID : nil,
            modelProfileID: profileID?.isEmpty == false ? profileID : nil,
            model: resolvedModel,
            reasoningEffort: request.reasoningEffort?.trimmed.isEmpty == false ? request.reasoningEffort?.trimmed : nil
        )
        let created: CloudThread = try await client.post("/v1/threads", body: body)
        recordThreadState(created)
        return CloudEventMapper.session(from: created)
    }

    func session(id: String) async throws -> JazSession {
        let detail: CloudThreadDetailResponse = try await client.get(Self.pathComponentPath(["v1", "threads", id]))
        recordThreadState(detail.thread)
        return CloudEventMapper.session(from: detail.thread)
    }

    func sessionMessages(id: String) async throws -> SessionMessagesPayload {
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
        if let maxSeq = events.map(\.seq).max() {
            recordSeq(maxSeq, for: id)
        }
        return CloudEventMapper.projectSnapshot(thread: detail.thread, events: events)
    }

    func sessionMessages(id: String, before cursor: TranscriptHistoryCursor) async throws -> SessionMessagesPayload {
        try await sessionMessages(id: id)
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
        let lastSeq = state.withLock { $0.latestSeqByThread[id] ?? 0 }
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

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> JazSession {
        switch mutation {
        case let .append(message):
            let text = effectivePromptText(message.text, attachmentIDs: message.attachmentIDs, sessionID: sessionID)
            guard !text.isEmpty else {
                return try await session(id: sessionID)
            }
            if threadStatus(for: sessionID) == "running" {
                try await steerThread(id: sessionID, text: text, mode: .queue)
            } else {
                let _: CloudCreateTurnResponse = try await client.post(
                    Self.pathComponentPath(["v1", "threads", sessionID, "turns"]),
                    body: CloudCreateTurnRequest(text: text, clientRequestID: UUID().uuidString)
                )
                setStatus("running", for: sessionID)
            }
            var updated = try await session(id: sessionID)
            if updated.status == "idle" {
                updated.status = "running"
            }
            return updated
        case .delete, .edit, .reorder, .steer:
            return try await session(id: sessionID)
        }
    }

    func steerThread(id: String, text: String, mode: CloudSteerMode) async throws {
        let _: CloudSteerResponse = try await client.post(
            Self.pathComponentPath(["v1", "threads", id, "steer"]),
            body: CloudSteerRequest(text: text, mode: mode, clientRequestID: UUID().uuidString)
        )
        setStatus("running", for: id)
    }

    func sendBackgroundMessage(sessionID: String, text: String) async throws {
        try await steerThread(id: sessionID, text: text, mode: .queue)
    }

    func streamMessage(sessionID: String, request: SendMessageRequest) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let (startAfterSeq, currentlyRunning) = state.withLock { state in
            (state.latestSeqByThread[sessionID] ?? 0, state.statusByThread[sessionID] == "running")
        }
        let messageText = effectivePromptText(request.message, attachmentIDs: request.attachmentIDs, sessionID: sessionID)
        let client = self.client
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                do {
                    let targetEpoch: Int
                    if currentlyRunning {
                        let response: CloudSteerResponse = try await client.post(
                            Self.pathComponentPath(["v1", "threads", sessionID, "steer"]),
                            body: CloudSteerRequest(
                                text: messageText,
                                mode: .steer,
                                clientRequestID: UUID().uuidString
                            )
                        )
                        targetEpoch = response.turn?.turnEpoch ?? 0
                    } else {
                        let response: CloudCreateTurnResponse = try await client.post(
                            Self.pathComponentPath(["v1", "threads", sessionID, "turns"]),
                            body: CloudCreateTurnRequest(
                                text: messageText,
                                clientRequestID: UUID().uuidString
                            )
                        )
                        targetEpoch = response.turn.turnEpoch
                    }
                    self?.setStatus("running", for: sessionID)
                    continuation.yield(AgentStreamEvent(type: "accepted"))

                    let eventsPath = Self.queryPath(
                        Self.pathComponentPath(["v1", "threads", sessionID, "events"]),
                        queryItems: [URLQueryItem(name: "after_seq", value: String(startAfterSeq))]
                    )
                    var tracker = CloudToolTracker()
                    for try await cloudEvent in client.streamGet(eventsPath, as: CloudSessionEvent.self) {
                        if Task.isCancelled { break }
                        self?.recordSeq(cloudEvent.seq, for: sessionID)
                        if targetEpoch > 0 && cloudEvent.turnEpoch > 0 && cloudEvent.turnEpoch < targetEpoch {
                            continue
                        }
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
        let queryItems = afterSeq.map { [URLQueryItem(name: "after_seq", value: String($0))] } ?? []
        let basePath = Self.pathComponentPath(["v1", "threads", sessionID, "events"])
        let path = queryItems.isEmpty ? basePath : Self.queryPath(basePath, queryItems: queryItems)
        let client = self.client
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                var tracker = CloudToolTracker()
                do {
                    for try await cloudEvent in client.streamGet(path, as: CloudSessionEvent.self) {
                        if Task.isCancelled { break }
                        self?.recordSeq(cloudEvent.seq, for: sessionID)
                        if cloudEvent.type == "turn_completed" {
                            self?.setStatus("idle", for: sessionID)
                        } else if cloudEvent.type == "turn_interrupted" {
                            self?.setStatus("interrupted", for: sessionID)
                        } else if cloudEvent.type == "turn_failed" {
                            self?.setStatus("error", for: sessionID)
                        } else if cloudEvent.type == "user_message" || cloudEvent.type == "assistant_delta" || cloudEvent.type == "thinking_delta" {
                            self?.setStatus("running", for: sessionID)
                        }
                        if let mapped = CloudEventMapper.projectLiveEvent(
                            cloudEvent,
                            threadID: sessionID,
                            tracker: &tracker
                        ) {
                            continuation.yield(mapped)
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

    // MARK: - Spaces, Boards & Sandboxed Widgets

    func listSpaces() async throws -> [CloudSpace] {
        let response: CloudSpacesResponse = try await client.get("/v1/spaces")
        return response.spaces ?? []
    }

    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        try await client.post("/v1/spaces", body: CloudCreateSpaceRequest(name: name, visibility: visibility))
    }

    func listBoards() async throws -> [CloudApp] {
        do {
            let response: CloudAppList = try await client.get("/v1/apps?kind=board")
            state.withLock { $0.boardAPI = .apps }
            return response.boards
        } catch let error as APIError where Self.isLegacyBoardAPI(error) {
            let response: LegacyCloudBoardsResponse = try await client.get("/v1/boards")
            state.withLock { $0.boardAPI = .legacy }
            return (response.boards ?? []).map(\.app)
        }
    }

    func boardDetail(id: String) async throws -> CloudBoardView {
        if state.withLock({ $0.boardAPI }) != .legacy {
            do {
                async let metadata: CloudAppResponse = client.get(Self.pathComponentPath(["v1", "apps", id]))
                let layout: CloudBoardLayout = try await client.get(Self.pathComponentPath(["v1", "apps", id, "board"]))
                let app = try await metadata.app
                guard app.isBoard else { throw APIError.invalidResponse }
                return CloudBoardView(app: app, layout: layout)
            } catch let error as APIError where Self.isLegacyBoardAPI(error) {
                // Older backends and legacy links use the same fallback here.
            }
        }
        let legacy: LegacyCloudBoardDetail = try await client.get(Self.pathComponentPath(["v1", "boards", id]))
        return legacy.view
    }

    func createBoard(name: String, visibility: String = "private") async throws -> CloudApp {
        struct AppRequest: Encodable {
            let kind = "board"
            var title: String
            var visibility: String
        }

        struct LegacyRequest: Encodable {
            var name: String
            var visibility: String
        }

        // Resolve compatibility with a read before choosing a write route.
        if state.withLock({ $0.boardAPI }) == nil {
            _ = try await listBoards()
        }
        if state.withLock({ $0.boardAPI }) == .legacy {
            let board: LegacyCloudBoard = try await client.post("/v1/boards", body: LegacyRequest(name: name, visibility: visibility))
            return board.app
        }
        let response: CloudAppResponse = try await client.post("/v1/apps", body: AppRequest(title: name, visibility: visibility))
        guard response.app.isBoard else { throw APIError.invalidResponse }
        return response.app
    }

    private static func isLegacyBoardAPI(_ error: APIError) -> Bool {
        guard case let .http(status, message) = error else { return false }
        switch status {
        case 404, 405, 501: return true
        case 400: return message == "kind must be artifact or document"
        default: return false
        }
    }

    func listApps() async throws -> CloudAppList {
        try await client.get("/v1/apps")
    }

    func boardTileContent(_ source: CloudBoardTile.ContentSource) async throws -> CloudBoardTileContent {
        switch source {
        case let .app(id, version):
            return try await appContent(id: id, version: version)
        case let .legacyWidget(id, version):
            return .html(try await widgetContentHTML(id: id, version: version))
        }
    }

    private func appContent(id: String, version: Int) async throws -> CloudBoardTileContent {
        let ticketPath = Self.pathComponentPath(["v1", "apps", id, "ticket"])
        let ticket: CloudAppContentTicket = try await client.post(Self.queryPath(
            ticketPath,
            queryItems: [URLQueryItem(name: "version", value: String(version))]
        ))
        let entryPath = Self.pathComponentPath(["app-content", id])
        let data = try await client.getData(
            Self.queryPath(entryPath, queryItems: [URLQueryItem(name: "ticket", value: ticket.ticket)]),
            includeCredentials: false
        )
        let content = String(decoding: data, as: UTF8.self)
        let fileExtension = (ticket.entryPath as NSString).pathExtension.lowercased()
        return ["md", "markdown"].contains(fileExtension) ? .markdown(content) : .html(content)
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

    func botFiles(botID: String) async throws -> [BotFile] {
        let response: CloudBotFilesResponse = try await client.get(Self.pathComponentPath(["v1", "bots", botID, "files"]))
        return (response.files ?? []).compactMap(Self.mapBotFile)
    }

    func saveBotFile(botID: String, name: BotFileName, content: String, version: String) async throws -> BotFile {
        let cloudName = name == .agents ? "BOTS.md" : name.rawValue
        let saved: CloudBotFile = try await client.put(
            Self.pathComponentPath(["v1", "bots", botID, "files", cloudName]),
            body: SaveBotFileRequest(content: content, version: version)
        )
        return Self.mapBotFile(saved) ?? BotFile(name: name, content: saved.content, version: saved.version, updatedAt: saved.updatedAt)
    }

    // MARK: - Skills, Plugins, MCP & Unsupported Local Endpoints

    func skills() async throws -> [SkillInfo] {
        let response: SkillsResponse = try await client.get("/v1/skills")
        return (response.skills ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func mcpEntrypoints() async throws -> [MCPEntrypoint] {
        []
    }

    func mcpAppHTML(serverID: String, tool: String) async throws -> String {
        throw APIError.http(status: 501, message: "Sidebar MCP apps are only available on local Jaz servers.")
    }

    func callMCPAppTool(serverID: String, request: Data) async throws -> Data {
        throw APIError.http(status: 501, message: "Sidebar MCP apps are only available on local Jaz servers.")
    }

    func plugins() async throws -> [Plugin] {
        []
    }

    func pluginPage(name: String) async throws -> PluginPage {
        throw APIError.http(status: 501, message: "Plugin pages are not available in Cloud mode on iOS.")
    }

    func sessionPluginViews(sessionID: String) async throws -> [PluginView] {
        []
    }

    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView {
        throw APIError.http(status: 501, message: "Plugin views are not available in Cloud mode on iOS.")
    }

    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue {
        .null
    }

    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws {}

    func repoInfo(sessionID: String) async throws -> RepoInfo {
        RepoInfo(git: false)
    }

    func repoChanges(sessionID: String) async throws -> RepoChanges {
        RepoChanges(base: nil, files: [], totalAdded: 0, totalDeleted: 0)
    }

    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?) async throws -> RepoFilePatch {
        throw APIError.http(status: 501, message: "Git diffs aren't available on Cloud threads.")
    }

    func pushRepoBranch(sessionID: String) async throws -> RepoInfo {
        throw APIError.http(status: 501, message: "Git actions aren't available on Cloud threads.")
    }

    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo {
        throw APIError.http(status: 501, message: "Git actions aren't available on Cloud threads.")
    }

    func mergeRepo(sessionID: String) async throws -> RepoMergeResult {
        throw APIError.http(status: 501, message: "Git actions aren't available on Cloud threads.")
    }

    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo {
        throw APIError.http(status: 501, message: "Git actions aren't available on Cloud threads.")
    }

    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo {
        throw APIError.http(status: 501, message: "Git actions aren't available on Cloud threads.")
    }

    func previewURL(for url: URL) async throws -> URL {
        url
    }

    func workspaceFiles(path: String) async throws -> WorkspaceFileIndex {
        WorkspaceFileIndex(root: path, entries: [], truncated: false)
    }

    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws {
        let text = request.text?.trimmed ?? ""
        guard !text.isEmpty else { return }
        try await steerThread(id: sessionID, text: text, mode: .steer)
    }

    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask {
        throw APIError.http(status: 501, message: "Interactive terminals aren't available on Cloud threads.")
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
        if paths.isEmpty {
            return "Attached \(ids.count == 1 ? "a file" : "\(ids.count) files")."
        }
        return "Attached files: " + paths.map { "/workspace/\($0)" }.joined(separator: ", ")
    }

    private static func attachmentKey(sessionID: String, attachmentID: String) -> String {
        "\(sessionID)|\(attachmentID)"
    }

    private func recordThreadStates(_ threads: [CloudThread]) {
        state.withLock { state in
            for thread in threads {
                state.statusByThread[thread.id] = CloudEventMapper.normalizeThreadStatus(thread.status)
                state.runIDByThread[thread.id] = thread.runID?.trimmed.nilIfEmpty ?? thread.id
                if let seq = thread.lastSeq, seq > (state.latestSeqByThread[thread.id] ?? 0) {
                    state.latestSeqByThread[thread.id] = seq
                }
            }
        }
    }

    private func recordThreadState(_ thread: CloudThread) {
        recordThreadStates([thread])
    }

    private func recordSeq(_ seq: Int, for threadID: String) {
        state.withLock { state in
            if seq > (state.latestSeqByThread[threadID] ?? 0) {
                state.latestSeqByThread[threadID] = seq
            }
        }
    }

    private func setStatus(_ status: String, for threadID: String) {
        state.withLock { $0.statusByThread[threadID] = status }
    }

    private func threadStatus(for threadID: String) -> String? {
        state.withLock { $0.statusByThread[threadID] }
    }

    private static func mapBotFile(_ file: CloudBotFile) -> BotFile? {
        let mappedName: BotFileName? = switch file.name.trimmed {
        case "BOTS.md", "AGENTS.md": .agents
        case "MEMORY.md": .memory
        default: nil
        }
        guard let mappedName else { return nil }
        return BotFile(name: mappedName, content: file.content, version: file.version, updatedAt: file.updatedAt)
    }
}
