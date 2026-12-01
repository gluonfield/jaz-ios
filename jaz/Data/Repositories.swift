import Foundation

protocol SessionRepository: AnyObject {
    var baseURL: String { get }

    func health() async throws -> HealthResponse
    func authCheck() async throws -> AuthCheckResponse
    func agentSettings() async throws -> AgentSettings
    func projects() async throws -> [Project]
    func addProject(path: String) async throws -> Project
    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult
    func unifiedProject(id: String) async throws -> JazProject
    func createUnifiedProject(_ request: ProjectCreateRequest) async throws -> JazProject
    func updateUnifiedProject(id: String, patch: ProjectPatchRequest) async throws -> JazProject
    func deleteUnifiedProject(id: String) async throws
    func projectDocument(projectID: String, kind: ProjectDocumentKind) async throws -> ProjectDocument
    func saveProjectDocument(
        projectID: String,
        kind: ProjectDocumentKind,
        content: String,
        expectedVersion: String
    ) async throws -> ProjectDocumentSaveOutcome
    func listProjectFiles(projectID: String, path: String) async throws -> [ProjectFileEntry]
    func downloadProjectFile(projectID: String, path: String) async throws -> Data
    func uploadProjectFile(projectID: String, path: String, data: Data, contentType: String) async throws -> ProjectFileEntry
    func createProjectDirectory(projectID: String, path: String) async throws -> ProjectFileEntry
    func renameProjectFile(projectID: String, oldPath: String, newPath: String) async throws -> ProjectFileEntry
    func deleteProjectFile(projectID: String, path: String) async throws
    func listOrgMembers() async throws -> [CloudOrgMember]
    func moveSession(id: String, toSpaceID spaceID: String?) async throws -> JazSession
    func filesystemDirs(path: String) async throws -> FilesystemDirs
    func listSessions() async throws -> [JazSession]
    func listArchivedSessions() async throws -> [JazSession]
    func listFeed() async throws -> [FeedItem]
    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult]
    func prepareSessionCreation(_ request: CreateSessionRequest) throws -> SessionCreation
    func session(id: String) async throws -> JazSession
    func sessionMessages(id: String) async throws -> SessionMessagesPayload
    func sessionMessages(id: String, before cursor: TranscriptHistoryCursor) async throws -> SessionMessagesPayload
    func uploadAttachment(
        sessionID: String, attachment: AttachmentUpload, progress: @escaping UploadProgress
    ) async throws -> Attachment
    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> QueueMutationReceipt
    func repoInfo(sessionID: String) async throws -> RepoInfo
    func repoChanges(sessionID: String, repo: String?) async throws -> RepoChanges
    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?, repo: String?) async throws -> RepoFilePatch
    func pushRepoBranch(sessionID: String) async throws -> RepoInfo
    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo
    func mergeRepo(sessionID: String) async throws -> RepoMergeResult
    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo
    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo
    func sessionFile(sessionID: String, path: String) async throws -> SessionFileRead
    func attachmentData(sessionID: String, attachmentID: String) async throws -> Data
    func sessionFileData(sessionID: String, path: String) async throws -> Data
    func authenticatedData(for url: URL) async throws -> Data
    func previewURL(for url: URL) async throws -> URL
    func workspaceFiles(path: String) async throws -> WorkspaceFileIndex
    func skills() async throws -> [SkillInfo]
    func mcpEntrypoints() async throws -> [MCPEntrypoint]
    func mcpAppHTML(serverID: String, tool: String) async throws -> String
    func callMCPAppTool(serverID: String, request: Data) async throws -> Data
    func plugins() async throws -> [Plugin]
    func pluginPage(name: String) async throws -> PluginPage
    /// The plugin views a thread has shown, latest first.
    func sessionPluginViews(sessionID: String) async throws -> [PluginView]
    /// Opens another view of a shown view's plugin on the same file.
    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView
    /// What a view saved for itself in this thread; null when it saved nothing.
    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue
    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws
    func setSessionArchived(id: String, archived: Bool) async throws -> JazSession
    func setSessionPinned(id: String, pinned: Bool) async throws -> JazSession
    func markThreadSeen(id: String) async throws -> JazSession
    func cancelSession(id: String) async throws
    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws
    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask
    /// Emits `accepted` once the backend admits the prompt.
    func streamMessage(sessionID: String, request: SendMessageRequest) -> AsyncThrowingStream<AgentStreamEvent, Error>
    func streamEvents(sessionID: String, afterSeq: Int?) -> AsyncThrowingStream<SessionEvent, Error>
    func sendBackgroundMessage(sessionID: String, text: String) async throws
    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate
    func listBots() async throws -> [Bot]
    func createBot(_ request: CreateBotRequest) async throws -> Bot
    func createBotGroup(_ request: CreateBotGroupRequest) async throws -> Bot
    func updateBot(id: String, patch: BotPatch) async throws -> Bot
    func setBotPins(ids: [String]) async throws
    func deleteBot(id: String) async throws
    func postGroupMessage(groupID: String, request: GroupMessageRequest) async throws
    func botRoutines(botID: String) async throws -> [BotRoutine]
    func setRoutineStatus(id: String, status: String) async throws
    func runRoutine(id: String) async throws
    func deleteRoutine(id: String) async throws
    func routineRuns(id: String) async throws -> [RoutineRun]
    func botActivity(botID: String) async throws -> BotActivityResponse
    func botSideChats(botID: String) async throws -> [JazSession]
    var botFiles: BotFilesAPI { get }
}

typealias SessionCreation = @MainActor () async throws -> JazSession

extension SessionRepository {
    func createSession(_ request: CreateSessionRequest) async throws -> JazSession {
        try await prepareSessionCreation(request)()
    }

    func repoChanges(sessionID: String) async throws -> RepoChanges {
        try await repoChanges(sessionID: sessionID, repo: nil)
    }

    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?) async throws -> RepoFilePatch {
        try await repoFileDiff(sessionID: sessionID, file: file, base: base, repo: nil)
    }

    func primaryBot() async throws -> Bot? {
        try await BotDirectory.primary(in: listBots())
    }
}

final class RemoteSessionRepository: SessionRepository {
    let client: APIClient

    var baseURL: String { client.baseURL }

    init(client: APIClient) {
        self.client = client
    }

    @MainActor
    func makeLiveVoiceSession(sessionID: String) -> LiveVoiceSession {
        LiveVoiceSession(client: client, sessionID: sessionID)
    }

    func health() async throws -> HealthResponse {
        try await client.get("/health")
    }

    func authCheck() async throws -> AuthCheckResponse {
        try await client.get("/v1/auth/check")
    }

    func agentSettings() async throws -> AgentSettings {
        try await client.get("/v1/settings/agents")
    }

    func projects() async throws -> [Project] {
        let response: ProjectsResponse = try await client.get("/v1/projects")
        return response.projects ?? []
    }

    func addProject(path: String) async throws -> Project {
        try await client.post("/v1/projects", body: AddProjectRequest(path: path))
    }

    private var projectsAPI: ProjectsAPI { ProjectsAPI(client: client) }

    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult {
        do {
            let list = try await projectsAPI.list(archived: archived)
            return ProjectListResult(projects: list, isLegacyFallback: false)
        } catch let error as APIError where Self.isMissingRoute(error) {
            if archived {
                return ProjectListResult(projects: [], isLegacyFallback: true)
            }
            let legacy = try await projects()
            return ProjectListResult(
                projects: legacy.map(JazProject.fromLegacyFolder),
                isLegacyFallback: true
            )
        }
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
        []
    }

    func moveSession(id: String, toSpaceID spaceID: String?) async throws -> JazSession {
        try await client.patch(
            Self.pathComponentPath(["v1", "threads", id]),
            body: ThreadSpacePatchRequest(spaceID: spaceID?.trimmed ?? "")
        )
    }

    private static func isMissingRoute(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
    }

    func filesystemDirs(path: String) async throws -> FilesystemDirs {
        try await client.get(Self.queryPath(
            "/v1/filesystem/dirs",
            queryItems: [URLQueryItem(name: "path", value: path)]
        ))
    }

    func listSessions() async throws -> [JazSession] {
        let response: SessionsResponse = try await client.get("/v1/sessions?include_children=true")
        return response.sessions ?? []
    }

    func listArchivedSessions() async throws -> [JazSession] {
        let response: SessionsResponse = try await client.get("/v1/sessions?archived=true&include_children=true")
        return response.sessions ?? []
    }

    func listFeed() async throws -> [FeedItem] {
        let response: FeedResponse = try await client.get("/v1/feed")
        return response.items ?? []
    }

    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        var queryItems = [URLQueryItem(name: "q", value: query)]
        if limit > 0 {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if includeArchived {
            queryItems.append(URLQueryItem(name: "include_archived", value: "true"))
        }
        let response: ThreadSearchResponse = try await client.get(
            Self.queryPath("/v1/search/threads", queryItems: queryItems)
        )
        return response.results ?? []
    }

    func prepareSessionCreation(_ request: CreateSessionRequest) -> SessionCreation {
        { [client] in try await client.post("/v1/sessions", body: request) }
    }

    func session(id: String) async throws -> JazSession {
        try await client.get("/v1/sessions/\(id)")
    }

    func sessionMessages(id: String) async throws -> SessionMessagesPayload {
        var payload: SessionMessagesPayload = try await client.get("/v1/sessions/\(id)/messages")
        payload.events = SessionEventLogic.hydrateEventLabels(payload)
        payload.messages = payload.messages ?? []
        payload.activity = payload.activity ?? []
        payload.events = payload.events ?? []
        return payload
    }

    func sessionMessages(id: String, before cursor: TranscriptHistoryCursor) async throws -> SessionMessagesPayload {
        var payload: SessionMessagesPayload = try await client.get(Self.queryPath(
            "/v1/sessions/\(id)/messages",
            queryItems: [
                URLQueryItem(name: "before_message_seq", value: String(cursor.beforeMessageSeq)),
                URLQueryItem(name: "before_event_seq", value: String(cursor.beforeEventSeq)),
                URLQueryItem(name: "history_revision", value: String(cursor.historyRevision)),
            ]
        ))
        payload.events = SessionEventLogic.hydrateEventLabels(payload)
        return payload
    }

    func uploadAttachment(
        sessionID: String, attachment: AttachmentUpload, progress: @escaping UploadProgress
    ) async throws -> Attachment {
        try await client.uploadMultipart(
            "/v1/sessions/\(sessionID)/attachments",
            fieldName: "file",
            fileName: attachment.name,
            mimeType: attachment.mimeType ?? "application/octet-stream",
            data: attachment.data,
            progress: progress
        )
    }

    func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async throws -> QueueMutationReceipt {
        .session(try await client.post("/v1/sessions/\(sessionID)/queue", body: mutation))
    }

    func repoInfo(sessionID: String) async throws -> RepoInfo {
        try await client.get("/v1/sessions/\(sessionID)/repo")
    }

    func repoChanges(sessionID: String, repo: String?) async throws -> RepoChanges {
        try await client.get("/v1/sessions/\(sessionID)/repo/changes")
    }

    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?, repo: String?) async throws -> RepoFilePatch {
        var queryItems = [URLQueryItem(name: "path", value: file.path)]
        if let oldPath = file.oldPath {
            queryItems.append(URLQueryItem(name: "old_path", value: oldPath))
        }
        if file.status == "untracked" {
            queryItems.append(URLQueryItem(name: "untracked", value: "1"))
        }
        if let base, !base.isEmpty {
            queryItems.append(URLQueryItem(name: "base", value: base))
        }
        return try await client.get(Self.queryPath("/v1/sessions/\(sessionID)/repo/diff", queryItems: queryItems))
    }

    func pushRepoBranch(sessionID: String) async throws -> RepoInfo {
        try await client.post("/v1/sessions/\(sessionID)/repo/push", body: Optional<EmptyBody>.none)
    }

    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo {
        let trimmed = message?.trimmed ?? ""
        let body = trimmed.isEmpty ? RepoCommitRequest(message: nil) : RepoCommitRequest(message: trimmed)
        return try await client.post("/v1/sessions/\(sessionID)/repo/commit", body: body)
    }

    func mergeRepo(sessionID: String) async throws -> RepoMergeResult {
        try await client.post("/v1/sessions/\(sessionID)/repo/merge", body: Optional<EmptyBody>.none)
    }

    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo {
        try await client.post("/v1/sessions/\(sessionID)/repo/merge-from-main", body: Optional<EmptyBody>.none)
    }

    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo {
        try await client.post("/v1/sessions/\(sessionID)/repo/restore-worktree", body: Optional<EmptyBody>.none)
    }

    func sessionFile(sessionID: String, path: String) async throws -> SessionFileRead {
        try await client.get(Self.queryPath(
            "/v1/sessions/\(sessionID)/file",
            queryItems: [URLQueryItem(name: "path", value: path)]
        ))
    }

    func attachmentData(sessionID: String, attachmentID: String) async throws -> Data {
        try await client.getData(Self.pathComponentPath(["v1", "sessions", sessionID, "attachments", attachmentID]))
    }

    func sessionFileData(sessionID: String, path: String) async throws -> Data {
        try await client.getData(Self.queryPath(
            "/v1/sessions/\(sessionID)/file",
            queryItems: [URLQueryItem(name: "path", value: path), URLQueryItem(name: "raw", value: "1")]
        ))
    }

    func authenticatedData(for url: URL) async throws -> Data {
        guard let relativePath = APIClient.sameOriginPath(for: url, baseURL: client.baseURL) else {
            throw APIError.invalidURL(url.absoluteString)
        }
        return try await client.getData(relativePath, accept: "image/*,*/*;q=0.8")
    }

    func previewURL(for url: URL) async throws -> URL {
        guard PreviewProxy.requiresRegistration(url) else { return url }
        let proxy: PreviewProxyResponse = try await client.post(
            "/v1/preview/proxies",
            body: PreviewProxyRequest(url: url.absoluteString)
        )
        return try await PreviewProxy.verifiedURL(from: proxy)
    }

    func workspaceFiles(path: String) async throws -> WorkspaceFileIndex {
        var index: WorkspaceFileIndex = try await client.get(Self.queryPath(
            "/v1/workspace/files",
            queryItems: [URLQueryItem(name: "path", value: path)]
        ))
        index.entries = index.entries.sorted { lhs, rhs in
            if lhs.dir != rhs.dir {
                return lhs.dir && !rhs.dir
            }
            let lhsDepth = lhs.path.filter { $0 == "/" }.count
            let rhsDepth = rhs.path.filter { $0 == "/" }.count
            if lhsDepth != rhsDepth {
                return lhsDepth < rhsDepth
            }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        return index
    }

    func skills() async throws -> [SkillInfo] {
        let response: SkillsResponse = try await client.get("/v1/skills")
        return (response.skills ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var mcpApps: MCPAppsAPI { MCPAppsAPI(client: client) }

    func mcpEntrypoints() async throws -> [MCPEntrypoint] {
        try await mcpApps.entrypoints()
    }

    func mcpAppHTML(serverID: String, tool: String) async throws -> String {
        try await mcpApps.appHTML(serverID: serverID, tool: tool)
    }

    /// Calls a tool on an app's own server through Jaz, which holds the
    /// authenticated MCP session; request and result stay in the wire format.
    func callMCPAppTool(serverID: String, request: Data) async throws -> Data {
        try await mcpApps.callTool(serverID: serverID, request: request)
    }

    func plugins() async throws -> [Plugin] {
        let installed: InstalledPlugins = try await client.get("/v1/plugins")
        return installed.plugins
    }

    func pluginPage(name: String) async throws -> PluginPage {
        try await client.get(Self.pathComponentPath(["v1", "plugins", name, "page"]))
    }

    func sessionPluginViews(sessionID: String) async throws -> [PluginView] {
        let overview: SessionPluginViews = try await client.get("/v1/sessions/\(sessionID)/overview")
        return overview.pluginViews ?? []
    }

    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView {
        try await client.post("/v1/sessions/\(sessionID)/plugin-views", body: request)
    }

    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue {
        try await client.get(Self.pluginViewStatePath(sessionID: sessionID, view: view))
    }

    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws {
        try await client.send(Self.pluginViewStatePath(sessionID: sessionID, view: view), method: "PUT", body: state)
    }

    private static func pluginViewStatePath(sessionID: String, view: PluginView) -> String {
        queryPath("/v1/sessions/\(sessionID)/plugin-views/state", queryItems: [
            URLQueryItem(name: "reference", value: view.reference ?? ""),
            URLQueryItem(name: "file", value: view.file)
        ])
    }

    func setSessionArchived(id: String, archived: Bool) async throws -> JazSession {
        try await client.post("/v1/sessions/\(id)/\(archived ? "archive" : "unarchive")", body: Optional<EmptyBody>.none)
    }

    func setSessionPinned(id: String, pinned: Bool) async throws -> JazSession {
        try await client.post("/v1/sessions/\(id)/\(pinned ? "pin" : "unpin")", body: Optional<EmptyBody>.none)
    }

    func markThreadSeen(id: String) async throws -> JazSession {
        try await client.post("/v1/sessions/\(id)/seen", body: Optional<EmptyBody>.none)
    }

    func cancelSession(id: String) async throws {
        let _: OKResponse = try await client.post("/v1/sessions/\(id)/cancel", body: Optional<EmptyBody>.none)
    }

    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws {
        let _: OKResponse = try await client.post("/v1/sessions/\(sessionID)/interactive-response", body: request)
    }

    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask {
        try await client.webSocketTask(Self.queryPath(
            "/v1/sessions/\(sessionID)/terminal",
            queryItems: [
                URLQueryItem(name: "cols", value: String(cols)),
                URLQueryItem(name: "rows", value: String(rows)),
            ]
        ))
    }

    func streamMessage(sessionID: String, request: SendMessageRequest) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        client.streamPost("/v1/sessions/\(sessionID)/messages:stream", body: request, as: AgentStreamEvent.self)
    }

    func streamEvents(sessionID: String, afterSeq: Int?) -> AsyncThrowingStream<SessionEvent, Error> {
        let queryItems = afterSeq.map { [URLQueryItem(name: "after_seq", value: String($0))] } ?? []
        let path = queryItems.isEmpty
            ? "/v1/sessions/\(sessionID)/events"
            : Self.queryPath("/v1/sessions/\(sessionID)/events", queryItems: queryItems)
        return client.streamGet(path, as: SessionEvent.self)
    }

    func setMessageReaction(threadID: String, messageID: String, emoji: String, action: MessageReactionAction) async throws -> MessageReactionsUpdate {
        try await client.setMessageReaction(threadID: threadID, messageID: messageID, emoji: emoji, action: action)
    }

    func sendBackgroundMessage(sessionID: String, text: String) async throws {
        try await client.send(
            Self.pathComponentPath(["v1", "sessions", sessionID, "agent", "input"]),
            method: "POST", body: ["message": text]
        )
    }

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
        let response: RoutineDetailResponse = try await client.get(Self.pathComponentPath(["v1", "loops", id]))
        return response.runs ?? []
    }

    func botActivity(botID: String) async throws -> BotActivityResponse {
        var activity: BotActivityResponse = try await client.get(Self.pathComponentPath(["v1", "bots", botID, "activity"]))
        activity.items = activity.items?.filter { $0.kind != .commitment }
        return activity
    }

    /// The threads a bot started itself, each with its current status.
    func botSideChats(botID: String) async throws -> [JazSession] {
        let response: SessionsResponse = try await client.get(Self.queryPath(
            "/v1/sessions",
            queryItems: [
                URLQueryItem(name: "parent_id", value: botID),
                URLQueryItem(name: "source_type", value: "bot_worker"),
            ]
        ))
        return response.sessions ?? []
    }

    var botFiles: BotFilesAPI { BotFilesAPI(client: client) }
}

struct EmptyBody: Encodable, Sendable {}

extension SessionRepository {
    nonisolated static func pathComponentPath(_ components: [String]) -> String {
        "/" + components
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? $0 }
            .joined(separator: "/")
    }

    nonisolated static func queryPath(_ path: String, queryItems: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.path = path
        components.queryItems = queryItems
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? path
    }
}

protocol ThreadCache {
    func sessions() -> [JazSession]
    func setSessions(_ sessions: [JazSession])
    func detail(for sessionID: String) -> ThreadDetail?
    func setDetail(_ detail: ThreadDetail, for sessionID: String)
    func clear()
    func archivedSessions() -> [JazSession]
    func setArchivedSessions(_ sessions: [JazSession])
    func bots() -> [Bot]
    func setBots(_ bots: [Bot])
    func projects(archived: Bool) -> [JazProject]
    func setProjects(_ projects: [JazProject], archived: Bool)
    func projectDetail(for projectID: String) -> JazProject?
    func setProjectDetail(_ project: JazProject)
    func projectDocument(projectID: String, kind: ProjectDocumentKind) -> ProjectDocument?
    func setProjectDocument(_ document: ProjectDocument, projectID: String, kind: ProjectDocumentKind)
    func projectFiles(projectID: String, dirPath: String) -> [ProjectFileEntry]?
    func setProjectFiles(_ entries: [ProjectFileEntry], projectID: String, dirPath: String)
    func removeProject(id: String)
    func setDetail(_ detail: ThreadDetail, for sessionID: String, coalesced: Bool)
    func persistStreamingEvents(_ liveEvents: [SessionEvent], cursor: Int?, onto base: ThreadDetail, for sessionID: String)
    func removeDetail(for sessionID: String)
    func switchScope()
    func purgeServer(_ baseURL: String)
    func flush() async
}

extension ThreadCache {
    func archivedSessions() -> [JazSession] { [] }
    func setArchivedSessions(_ sessions: [JazSession]) {}
    func bots() -> [Bot] { [] }
    func setBots(_ bots: [Bot]) {}
    func projects(archived: Bool) -> [JazProject] { [] }
    func setProjects(_ projects: [JazProject], archived: Bool) {}
    func projectDetail(for projectID: String) -> JazProject? { nil }
    func setProjectDetail(_ project: JazProject) {}
    func projectDocument(projectID: String, kind: ProjectDocumentKind) -> ProjectDocument? { nil }
    func setProjectDocument(_ document: ProjectDocument, projectID: String, kind: ProjectDocumentKind) {}
    func projectFiles(projectID: String, dirPath: String) -> [ProjectFileEntry]? { nil }
    func setProjectFiles(_ entries: [ProjectFileEntry], projectID: String, dirPath: String) {}
    func removeProject(id: String) {}
    func setDetail(_ detail: ThreadDetail, for sessionID: String, coalesced: Bool) {
        setDetail(detail, for: sessionID)
    }
    func persistStreamingEvents(_ liveEvents: [SessionEvent], cursor: Int?, onto base: ThreadDetail, for sessionID: String) {}
    func removeDetail(for sessionID: String) {}
    func switchScope() {}
    func purgeServer(_ baseURL: String) {}
    func flush() async {}
}

final class InMemoryThreadCache: ThreadCache {
    private var cachedSessions: [JazSession] = []
    private var details: [String: ThreadDetail] = [:]

    func sessions() -> [JazSession] {
        cachedSessions
    }

    func setSessions(_ sessions: [JazSession]) {
        cachedSessions = sessions
    }

    func detail(for sessionID: String) -> ThreadDetail? {
        details[sessionID]
    }

    func setDetail(_ detail: ThreadDetail, for sessionID: String) {
        details[sessionID] = detail
    }

    func clear() {
        cachedSessions = []
        details = [:]
    }
}

/// Keeps the thread list on disk, so the app opens on the list it last showed
/// while the first refresh is in flight. Thread details stay in memory.
final class StoredThreadCache: ThreadCache {
    private struct Snapshot: Codable {
        var server: String
        var sessions: [JazSession]
    }

    private let file: URL
    private let server: () -> String?
    private let writes = DispatchQueue(label: "jaz.thread-cache", qos: .utility)
    private var cachedSessions: [JazSession] = []
    private var details: [String: ThreadDetail] = [:]

    /// `server` names the backend whose list is current; a list saved for
    /// another server is never shown.
    init(file: URL, server: @escaping () -> String?) {
        self.file = file
        self.server = server
        if let data = try? Data(contentsOf: file),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
           snapshot.server == server() {
            cachedSessions = snapshot.sessions
        }
    }

    func sessions() -> [JazSession] {
        cachedSessions
    }

    func setSessions(_ sessions: [JazSession]) {
        guard sessions != cachedSessions else { return }
        cachedSessions = sessions
        guard let server = server(),
              let data = try? JSONEncoder().encode(Snapshot(server: server, sessions: sessions)) else {
            return
        }
        let file = file
        writes.async {
            try? data.write(to: file, options: .atomic)
        }
    }

    func detail(for sessionID: String) -> ThreadDetail? {
        details[sessionID]
    }

    func setDetail(_ detail: ThreadDetail, for sessionID: String) {
        details[sessionID] = detail
    }

    func clear() {
        cachedSessions = []
        details = [:]
        let file = file
        writes.async {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

nonisolated struct ThreadDetail: Codable, Hashable, Sendable {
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
    var sessionUpdated: ParsedTimestamp?
    var latestActivity: ParsedTimestamp?
    var latestUserMessage: ParsedTimestamp?
    var hasEarlier: Bool
    var historyCursor: TranscriptHistoryCursor?
    var historyRevision: Int?
    var latestEventSeq: Int?
    var serverHead: Int?
    var replayCursor: Int?
    var latestPageEventBoundary: Int

    private enum CodingKeys: String, CodingKey {
        case session
        case messages
        case events
        case activity
        case acpState
        case acpActiveOperation
        case acpAssistant
        case acpThought
        case acpModes
        case acpPlan
        case acpToolCalls
        case acpPermissions
        case acpError
        case acpChildren
        case hasEarlier
        case historyCursor
        case historyRevision
        case latestEventSeq
        case serverHead
        case replayCursor
        case latestPageEventBoundary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try container.decode(JazSession.self, forKey: .session)
        messages = try container.decode([ChatMessage].self, forKey: .messages)
        events = try container.decode([SessionEvent].self, forKey: .events)
        activity = try container.decode([ActivityEntry].self, forKey: .activity)
        acpState = try container.decodeIfPresent(String.self, forKey: .acpState)
        acpActiveOperation = try container.decodeIfPresent(String.self, forKey: .acpActiveOperation)
        acpAssistant = try container.decodeIfPresent(String.self, forKey: .acpAssistant)
        acpThought = try container.decodeIfPresent(String.self, forKey: .acpThought)
        acpModes = try container.decodeIfPresent(ACPModeState.self, forKey: .acpModes)
        acpPlan = try container.decode([PlanEntry].self, forKey: .acpPlan)
        acpToolCalls = try container.decode([ACPToolCall].self, forKey: .acpToolCalls)
        acpPermissions = try container.decode([ACPPermission].self, forKey: .acpPermissions)
        acpError = try container.decodeIfPresent(String.self, forKey: .acpError)
        acpChildren = try container.decode([ACPJobSnapshot].self, forKey: .acpChildren)
        hasEarlier = try container.decode(Bool.self, forKey: .hasEarlier)
        historyCursor = try container.decodeIfPresent(TranscriptHistoryCursor.self, forKey: .historyCursor)
        historyRevision = try container.decodeIfPresent(Int.self, forKey: .historyRevision)
        latestEventSeq = try container.decodeIfPresent(Int.self, forKey: .latestEventSeq)
        serverHead = try container.decodeIfPresent(Int.self, forKey: .serverHead)
        replayCursor = try container.decodeIfPresent(Int.self, forKey: .replayCursor)
        latestPageEventBoundary = try container.decode(Int.self, forKey: .latestPageEventBoundary)
        sessionUpdated = ParsedTimestamp(raw: session.updatedAt)
        latestActivity = Self.latestActivity(events: events, activity: activity)
        latestUserMessage = Self.latestUserMessage(messages: messages)
    }

    /// A compaction the backend runs for the thread, such as one the user asked for.
    var compacting: Bool {
        acpActiveOperation == "compact"
    }

    /// The event a live stream picks up after: the thread's latest, or the
    /// newest loaded when the server gives none.
    var resumeSeq: Int? {
        replayCursor ?? latestEventSeq ?? events.compactMap(\.seq).max()
    }

    init(payload: SessionMessagesPayload) {
        session = payload.session
        messages = payload.messages ?? []
        events = payload.events ?? []
        activity = payload.activity ?? []
        acpState = payload.acpState
        acpActiveOperation = payload.acpActiveOperation
        acpAssistant = payload.acpAssistant
        acpThought = payload.acpThought
        acpModes = payload.acpModes
        acpPlan = payload.acpPlan ?? []
        acpToolCalls = payload.acpToolCalls ?? []
        acpPermissions = payload.acpPermissions ?? []
        acpError = payload.acpError
        acpChildren = payload.acpChildren ?? []
        sessionUpdated = ParsedTimestamp(raw: session.updatedAt)
        latestActivity = Self.latestActivity(events: events, activity: activity)
        latestUserMessage = Self.latestUserMessage(messages: messages)
        hasEarlier = payload.hasEarlier == true
        historyCursor = TranscriptHistoryCursor(payload: payload)
        historyRevision = payload.historyRevision
        latestEventSeq = payload.latestEventSeq
        serverHead = payload.serverHead
        replayCursor = payload.replayCursor ?? payload.lastSeq
        latestPageEventBoundary = payload.oldestSeq ?? payload.beforeEventSeq ?? 0
    }

    var ownACPSnapshot: ACPJobSnapshot? {
        let runtime = session.runtime.lowercased()
        let runtimeType = session.runtimeRef?.type.lowercased()
        guard runtime == "acp" || runtimeType == "acp" else { return nil }

        let eventsCoverOwnACP = events.contains { event in
            ["acp_message", "acp_thought", "acp_tool"].contains(event.type) &&
                event.acp?.id == session.id
        } || hasStoredAssistantMessage(acpAssistant)

        return ACPJobSnapshot(
            id: session.id,
            slug: session.slug,
            title: session.title,
            parentID: session.parentID,
            acpAgent: session.runtimeRef?.agent ?? "acp",
            acpSession: session.runtimeRef?.sessionID ?? "",
            state: acpState ?? session.status,
            stopReason: nil,
            assistant: eventsCoverOwnACP ? nil : acpAssistant,
            thought: eventsCoverOwnACP ? nil : acpThought,
            error: acpError,
            modes: acpModes,
            plan: acpPlan.isEmpty ? nil : acpPlan,
            toolCalls: eventsCoverOwnACP || acpToolCalls.isEmpty ? nil : acpToolCalls,
            permissions: acpPermissions.isEmpty ? nil : acpPermissions,
            parentVisible: nil,
            updatedAt: session.updatedAt
        )
    }

    private func hasStoredAssistantMessage(_ text: String?) -> Bool {
        guard let expected = text?.trimmed, !expected.isEmpty else { return false }
        return messages.contains { message in
            guard message.role == "assistant" else { return false }
            let blockText = message.blocks
                .filter { $0.type == "text" }
                .compactMap { $0.text?.trimmed }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            return message.content.trimmed == expected || blockText == expected
        }
    }

    static func latestActivity(events: [SessionEvent], activity: [ActivityEntry]) -> ParsedTimestamp? {
        var latest: ParsedTimestamp?
        for event in events {
            latest = ParsedTimestamp.latest(latest, ParsedTimestamp(raw: event.at))
        }
        for entry in activity {
            latest = ParsedTimestamp.latest(latest, ParsedTimestamp(raw: entry.at))
        }
        return latest
    }

    private static func latestUserMessage(messages: [ChatMessage]) -> ParsedTimestamp? {
        var latest: ParsedTimestamp?
        for message in messages where message.role == "user" {
            latest = ParsedTimestamp.latest(latest, ParsedTimestamp(raw: message.createdAt))
        }
        return latest
    }
}
