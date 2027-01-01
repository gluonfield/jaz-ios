import Foundation

protocol SessionRepository: AnyObject {
    var client: APIClient { get }
    var capabilities: HealthResponse.Capabilities? { get }
    func updateCapabilities(_ capabilities: HealthResponse.Capabilities?)
    var baseURL: String { get }
    var swarmAPI: SwarmAPI? { get }

    func health() async throws -> HealthResponse
    func authCheck() async throws -> AuthCheckResponse
    func agentSettings() async throws -> AgentSettings
    /// The models `agent` lists apart from its settings, or nil when `agentSettings()` carries them.
    func agentModels(agent: String) async throws -> [ModelCatalogEntry]?
    func projects() async throws -> [Project]
    var projectsAPI: ProjectsAPI { get }
    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult
    func resolveThreadRequest(_ request: CreateThread) throws -> CreateThread
    func rememberThreadFiles(_ thread: JazSession, messages: [ChatMessage])
    func uploadAttachment(
        sessionID: String, attachment: AttachmentUpload, progress: @escaping UploadProgress
    ) async throws -> Attachment
    func repoInfo(sessionID: String) async throws -> RepoInfo
    func repoChanges(sessionID: String, repo: String?) async throws -> RepoChanges
    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?, repo: String?) async throws -> RepoFilePatch
    func pushRepoBranch(sessionID: String) async throws -> RepoInfo
    func pushRepoBranch(sessionID: String, repo: String?, commitMessage: String?) async throws -> RepoInfo
    func createRepoPR(sessionID: String, request: CloudRepoPRRequest) async throws -> CloudRepoPRResult
    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo
    func mergeRepo(sessionID: String) async throws -> RepoMergeResult
    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo
    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo
    func sessionFile(sessionID: String, path: String) async throws -> SessionFileRead
    func attachmentData(sessionID: String, attachmentID: String, uri: String?) async throws -> Data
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
    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws
    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask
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
    var botFiles: BotFilesAPI { get }
}

typealias SessionCreation = @MainActor () async throws -> JazSession

enum SessionMessagesDeltaResult: Sendable {
    case notModified(etag: String?)
    case delta(SessionMessagesPayload)
    case conflict
}

extension SessionRepository {
    var swarmAPI: SwarmAPI? { nil }
    var supportsQueueMutations: Bool { capabilities?.queueMutations == true }
    func resolveThreadRequest(_ request: CreateThread) throws -> CreateThread { request }
    func rememberThreadFiles(_ thread: JazSession, messages: [ChatMessage]) {}

    static func isMissingRoute(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
    }

    func createSession(_ request: CreateThread) async throws -> JazSession {
        try await prepareSessionCreation(request)()
    }

    func repoChanges(sessionID: String) async throws -> RepoChanges {
        try await repoChanges(sessionID: sessionID, repo: nil)
    }

    func repoFileDiff(sessionID: String, file: RepoFileChange, base: String?) async throws -> RepoFilePatch {
        try await repoFileDiff(sessionID: sessionID, file: file, base: base, repo: nil)
    }

    func pushRepoBranch(sessionID: String, repo: String?, commitMessage: String?) async throws -> RepoInfo {
        try await pushRepoBranch(sessionID: sessionID)
    }

    func createRepoPR(sessionID: String, request: CloudRepoPRRequest) async throws -> CloudRepoPRResult {
        throw APIError.unsupported("Server-side pull request creation is unavailable on this server.")
    }

    func primaryBot() async throws -> Bot? {
        try await BotDirectory.primary(in: listBots())
    }
}

final class RemoteSessionRepository: SessionRepository {
    let client: APIClient
    var swarmAPI: SwarmAPI? { SwarmAPI(client: client) }

    var baseURL: String { client.baseURL }

    private(set) var capabilities: HealthResponse.Capabilities?

    init(client: APIClient, capabilities: HealthResponse.Capabilities? = nil) {
        self.client = client
        self.capabilities = capabilities
    }

    func updateCapabilities(_ capabilities: HealthResponse.Capabilities?) {
        self.capabilities = capabilities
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

    /// Each agent's own list, as Desktop reads it; Antigravity's is missing from its settings.
    func agentModels(agent: String) async throws -> [ModelCatalogEntry]? {
        let catalog: AgentModelCatalog = try await client.get(
            Self.pathComponentPath(["v1", "acp", "agents", agent, "models"])
        )
        return catalog.models ?? []
    }

    func projects() async throws -> [Project] {
        let response: ProjectsResponse = try await client.get("/v1/projects")
        return response.projects ?? []
    }

    var projectsAPI: ProjectsAPI { ProjectsAPI(client: client) }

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

    func repoInfo(sessionID: String) async throws -> RepoInfo {
        try await client.get(Self.threadPath(sessionID, "repo"))
    }

    func repoChanges(sessionID: String, repo: String?) async throws -> RepoChanges {
        try await client.get(Self.threadPath(sessionID, "repo", "changes"))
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
        return try await client.get(Self.queryPath(Self.threadPath(sessionID, "repo", "diff"), queryItems: queryItems))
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
            Self.pathComponentPath(["v1", "sessions", sessionID, "file"]),
            queryItems: [URLQueryItem(name: "path", value: path)]
        ))
    }

    func attachmentData(sessionID: String, attachmentID: String, uri: String? = nil) async throws -> Data {
        try await client.getData(Self.pathComponentPath(["v1", "sessions", sessionID, "attachments", attachmentID]))
    }

    func sessionFileData(sessionID: String, path: String) async throws -> Data {
        try await client.getData(Self.queryPath(
            Self.pathComponentPath(["v1", "sessions", sessionID, "file"]),
            queryItems: [URLQueryItem(name: "path", value: path), URLQueryItem(name: "raw", value: "1")]
        ))
    }

    func authenticatedData(for url: URL) async throws -> Data {
        guard let relativePath = APIClient.sameOriginPath(for: url, baseURL: client.baseURL) else {
            throw APIError.invalidURL(url.absoluteString)
        }
        // A session file otherwise returns JSON metadata, even for image/*.
        var path = relativePath
        if url.path.wholeMatch(of: #/\/v1/sessions/[^/]+/file/#) != nil,
           URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "raw" }) != true {
            path += url.query == nil ? "?raw=1" : "&raw=1"
        }
        return try await client.getData(path, accept: "image/*,*/*;q=0.8")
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
        let catalog: PluginCatalog = try await client.get("/v1/plugins")
        return catalog.plugins
    }

    func pluginPage(name: String) async throws -> PluginPage {
        try await client.get(Self.pathComponentPath(["v1", "plugins", name, "page"]))
    }

    func answerInteractive(sessionID: String, request: InteractiveResponseRequest) async throws {
        let _: OKResponse = try await client.post("/v1/sessions/\(sessionID)/interactive-response", body: request)
    }

    func terminalWebSocket(sessionID: String, cols: Int, rows: Int) async throws -> URLSessionWebSocketTask {
        try await client.webSocketTask(Self.queryPath(
            Self.pathComponentPath(["v1", "sessions", sessionID, "terminal"]),
            queryItems: [
                URLQueryItem(name: "cols", value: String(cols)),
                URLQueryItem(name: "rows", value: String(rows)),
            ]
        ))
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
        components.percentEncodedPath = path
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
    func projectOverview(for projectID: String) -> ProjectOverview?
    func setProjectOverview(_ overview: ProjectOverview, for projectID: String)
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
    func projectOverview(for projectID: String) -> ProjectOverview? { nil }
    func setProjectOverview(_ overview: ProjectOverview, for projectID: String) {}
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
    var outbox: [OutboxEntry]?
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
    var historyCursor: HistoryCursor?
    var historyRevision: Int?
    var latestEventSeq: Int?
    var serverHead: Int?
    var replayCursor: Int?
    var latestPageEventBoundary: Int
    var etag: String?
    var etagAfterSeq: Int?
    var historyValidators: HistoryValidators?

    private enum CodingKeys: String, CodingKey {
        case session
        case messages, outbox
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
        case etag
        case etagAfterSeq
        case historyValidators
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try container.decode(JazSession.self, forKey: .session)
        messages = try container.decode([ChatMessage].self, forKey: .messages)
        outbox = try container.decodeIfPresent([OutboxEntry].self, forKey: .outbox)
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
        historyCursor = try container.decodeIfPresent(HistoryCursor.self, forKey: .historyCursor)
        historyRevision = try container.decodeIfPresent(Int.self, forKey: .historyRevision)
        latestEventSeq = try container.decodeIfPresent(Int.self, forKey: .latestEventSeq)
        serverHead = try container.decodeIfPresent(Int.self, forKey: .serverHead)
        replayCursor = try container.decodeIfPresent(Int.self, forKey: .replayCursor)
        latestPageEventBoundary = try container.decode(Int.self, forKey: .latestPageEventBoundary)
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        etagAfterSeq = try container.decodeIfPresent(Int.self, forKey: .etagAfterSeq)
        historyValidators = try container.decodeIfPresent(HistoryValidators.self, forKey: .historyValidators)
        sessionUpdated = ParsedTimestamp(raw: session.updatedAt)
        latestActivity = Self.latestActivity(events: events, activity: activity)
        latestUserMessage = Self.latestUserMessage(messages: messages)
    }

    /// A compaction the backend runs for the thread, such as one the user asked for.
    var compacting: Bool {
        acpActiveOperation == "compact"
    }

    init(payload: SessionMessagesPayload) {
        session = payload.session
        messages = payload.messages ?? []
        outbox = payload.outbox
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
        historyCursor = payload.earlierCursor
        historyRevision = payload.historyRevision
        latestEventSeq = payload.latestEventSeq
        serverHead = payload.serverHead
        historyValidators = payload.historyValidators
        replayCursor = payload.replayCursor
        latestPageEventBoundary = payload.oldestSeq ?? 0
        etag = payload.etag
        etagAfterSeq = nil
    }

    func ownACPSnapshot(liveEvents: [SessionEvent] = []) -> ACPJobSnapshot? {
        guard session.isACP else { return nil }

        // Cloud can persist the answer separately from tool and thought events.
        // Local's job snapshot instead repeats the whole projected run.
        func ownActivity(_ event: SessionEvent) -> Bool {
            event.acp?.id == session.id && ["acp_message", "acp_thought", "acp_tool"].contains(event.type)
        }
        let activityCovered = events.contains(where: ownActivity) || liveEvents.contains(where: ownActivity)
        let answerCovered = session.backend == "cloud"
            ? hasProjectedAnswer(liveEvents: liveEvents)
            : activityCovered

        return ACPJobSnapshot(
            id: session.id,
            slug: session.slug,
            title: session.title,
            parentID: session.parentID,
            acpAgent: session.runtimeRef?.agent ?? "acp",
            acpSession: session.runtimeRef?.sessionID ?? "",
            state: acpState ?? session.status,
            stopReason: nil,
            assistant: answerCovered || hasStoredAssistantMessage(acpAssistant) ? nil : acpAssistant,
            thought: activityCovered ? nil : acpThought,
            error: acpError,
            modes: acpModes,
            plan: acpPlan.isEmpty ? nil : acpPlan,
            toolCalls: activityCovered || acpToolCalls.isEmpty ? nil : acpToolCalls,
            permissions: acpPermissions.isEmpty ? nil : acpPermissions,
            parentVisible: nil,
            updatedAt: session.updatedAt
        )
    }

    private func hasProjectedAnswer(liveEvents: [SessionEvent]) -> Bool {
        guard let text = acpAssistant?.trimmed.nilIfEmpty else { return false }
        func ownAnswer(_ event: SessionEvent) -> Bool {
            guard (event.acp?.id ?? event.sessionID) == session.id, event.acp?.assistantPhase != .commentary,
                  event.acpAnswer != nil else { return false }
            guard let start = latestUserMessage?.date, let date = ISODate.parse(event.at) else { return true }
            return date >= start
        }
        return liveEvents.contains(where: ownAnswer) || events.contains { ownAnswer($0) && $0.acpAnswer?.trimmed == text }
    }

    private func hasStoredAssistantMessage(_ text: String?) -> Bool {
        guard let expected = text?.trimmed, !expected.isEmpty else { return false }
        return messages.reversed().prefix { $0.role != "user" }.contains { message in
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

    static func latestUserMessage(messages: [ChatMessage]) -> ParsedTimestamp? {
        var latest: ParsedTimestamp?
        for message in messages where message.role == "user" {
            latest = ParsedTimestamp.latest(latest, ParsedTimestamp(raw: message.createdAt))
        }
        return latest
    }
}
