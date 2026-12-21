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
        var runIDByThread: [String: String] = [:]
        var attachmentRelpathByID: [String: String] = [:]
        var runIDTasks: [String: InFlightTask<String>] = [:]
        var ticketRefresh: InFlightTask<String?>?
    }

    let client: APIClient
    var swarmAPI: SwarmAPI? { SwarmAPI(client: client) }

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
        let mapped = CloudModelMapping.agentSettings(from: response.models ?? [])
        state.withLock { $0.modelCatalog = mapped.index }
        return mapped.settings
    }

    /// A model profile's models come with it in `/v1/models`.
    func agentModels(agent: String) async throws -> [ModelCatalogEntry]? {
        nil
    }

    // MARK: - Legacy Projects Route (Cloud uses canonical Projects via ProjectsAPI)

    func projects() async throws -> [Project] {
        throw APIError.unsupported("Use Projects to organise Cloud chats.")
    }

    // MARK: - Threads

    func resolveThreadRequest(_ request: CreateThread) throws -> CreateThread {
        try state.withLock { try $0.modelCatalog.resolve(request) }
    }

    // MARK: - Unified Projects & Chat Filing

    var projectsAPI: ProjectsAPI { ProjectsAPI(client: client) }

    func listUnifiedProjects(archived: Bool) async throws -> ProjectListResult {
        ProjectListResult(projects: try await projectsAPI.list(archived: archived), isLegacyFallback: false)
    }

    func listSpaces() async throws -> [CloudSpace] {
        try await projectsAPI.list(archived: false)
    }

    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        try await projectsAPI.create(ProjectCreateRequest(name: name, visibility: visibility))
    }

    var publishedApps: PublishedAppsAPI { PublishedAppsAPI(client: client) }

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
                if let thread: JazSession = try? await client.get(Self.threadPath(threadID)) {
                    let runID = thread.runID ?? thread.id
                    self?.state.withLock { $0.runIDByThread[threadID] = runID }
                    return runID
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

    func rememberThreadFiles(_ thread: JazSession, messages: [ChatMessage]) {
        let threadID = thread.id
        state.withLock { state in
            let effectiveRunID = thread.runID ?? state.runIDByThread[threadID] ?? threadID
            state.runIDByThread[threadID] = effectiveRunID
            for message in messages {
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
}
