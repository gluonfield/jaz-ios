import CryptoKit
import Foundation
import os

/// Cloud-specific workspace APIs layered cleanly beside `SessionRepository` so Spaces,
/// Boards, Live Widgets, and direct Cloud turn steering remain decoupled from local mode.
protocol CloudWorkspaceRepository: SessionRepository {
    func listSpaces() async throws -> [CloudSpace]
    func createSpace(name: String, visibility: String) async throws -> CloudSpace
    func listBoards() async throws -> [CloudBoard]
    func boardDetail(id: String) async throws -> CloudBoardDetail
    func createBoard(name: String, visibility: String) async throws -> CloudBoard
    func listWidgets() async throws -> [CloudWidget]
    func widgetContentHTML(id: String, version: Int?) async throws -> String
    func steerThread(id: String, text: String, mode: CloudSteerMode) async throws
    func rotateLoopWebhookSecret(id: String) async throws -> CloudLoopWebhookSecret
    func updateResourceTicket(_ ticket: AuthResourceTicket?)
}

final class CloudSessionRepository: CloudWorkspaceRepository {
    private static let maxUploadSizeBytes = 100 * 1024 * 1024
    private static let filePreviewReadLimit = 1024 * 1024

    private struct MutableState: Sendable {
        var resourceTicket: AuthResourceTicket?
        var profileByModel: [String: String] = [:]
        var latestSeqByThread: [String: Int] = [:]
        var statusByThread: [String: String] = [:]
        var runIDByThread: [String: String] = [:]
        var attachmentRelpathByID: [String: String] = [:]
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

    func listBoards() async throws -> [CloudBoard] {
        let response: CloudBoardsResponse = try await client.get("/v1/boards")
        return response.boards ?? []
    }

    func boardDetail(id: String) async throws -> CloudBoardDetail {
        try await client.get(Self.pathComponentPath(["v1", "boards", id]))
    }

    func createBoard(name: String, visibility: String = "private") async throws -> CloudBoard {
        try await client.post("/v1/boards", body: CloudCreateBoardRequest(name: name, visibility: visibility))
    }

    func listWidgets() async throws -> [CloudWidget] {
        let response: CloudWidgetsResponse = try await client.get("/v1/widgets")
        return response.widgets ?? []
    }

    func widgetContentHTML(id: String, version: Int? = nil) async throws -> String {
        let ticket = await ensureFreshResourceTicket()
        do {
            return try await fetchWidgetHTML(id: id, version: version, ticket: ticket)
        } catch let APIError.http(status, _) where status == 401 {
            let refreshed = await refreshResourceTicket()
            guard refreshed != ticket else {
                throw APIError.http(status: 401, message: "Widget authorization expired.")
            }
            return try await fetchWidgetHTML(id: id, version: version, ticket: refreshed)
        }
    }

    private func fetchWidgetHTML(id: String, version: Int?, ticket: String?) async throws -> String {
        var queryItems: [URLQueryItem] = []
        if let ticket, !ticket.isEmpty {
            queryItems.append(URLQueryItem(name: "ticket", value: ticket))
        }
        if let version, version > 0 {
            queryItems.append(URLQueryItem(name: "version", value: String(version)))
        }
        let basePath = Self.pathComponentPath(["v1", "widgets", id, "content"])
        let path = queryItems.isEmpty ? basePath : Self.queryPath(basePath, queryItems: queryItems)
        let data = try await client.getData(path, accept: "text/html")
        return String(decoding: data, as: UTF8.self)
    }

    private func ensureFreshResourceTicket() async -> String? {
        if let ticket = state.withLock({ $0.resourceTicket }), ticket.isFresh() {
            return ticket.token
        }
        return await refreshResourceTicket()
    }

    private func refreshResourceTicket() async -> String? {
        guard let profile: CloudProfile = try? await client.get("/v1/auth/me"),
              let ticket = profile.resourceTicket,
              !ticket.token.trimmed.isEmpty
        else { return nil }
        state.withLock { $0.resourceTicket = ticket }
        return ticket.token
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

    func uploadAttachment(sessionID: String, attachment: AttachmentUpload) async throws -> Attachment {
        guard attachment.data.count <= Self.maxUploadSizeBytes else {
            throw APIError.http(status: 413, message: "Upload exceeds 100 MiB limit.")
        }
        let runID = await resolveRunID(for: sessionID)
        let relpath = try Self.normalizeUploadRelpath(attachment.name)
        let contentType = attachment.mimeType?.trimmed.nilIfEmpty ?? "application/octet-stream"
        let sha256 = Self.sha256Hex(attachment.data)

        let presigned: CloudPresignUploadResponse = try await client.post(
            Self.pathComponentPath(["v1", "runs", runID, "uploads", "presign"]),
            body: CloudPresignUploadRequest(
                relpath: relpath,
                contentType: contentType,
                sha256: sha256,
                sizeBytes: attachment.data.count
            )
        )
        let putURL = try resolveExternalURL(
            presigned.putURL,
            relativeTo: URL(string: client.baseURL),
            errorMessage: "Upload presign URL must use HTTPS or loopback."
        )
        let uploadContentType = presigned.contentType?.trimmed.nilIfEmpty ?? contentType
        var putRequest = URLRequest(url: putURL)
        putRequest.httpMethod = "PUT"
        putRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        var hasContentType = false
        for (header, value) in presigned.headers ?? [:] {
            if header.caseInsensitiveCompare("Authorization") == .orderedSame {
                continue
            }
            if header.caseInsensitiveCompare("Content-Type") == .orderedSame {
                hasContentType = true
            }
            putRequest.setValue(value, forHTTPHeaderField: header)
        }
        if !hasContentType {
            putRequest.setValue(uploadContentType, forHTTPHeaderField: "Content-Type")
        }

        let (putResponseData, putResponse) = try await client.session.upload(for: putRequest, from: attachment.data)
        guard let putHTTP = putResponse as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(putHTTP.statusCode) else {
            let detail = Self.httpErrorMessage(from: putResponseData, response: putHTTP)
            throw APIError.http(status: putHTTP.statusCode, message: "Upload storage rejected file (\(detail)).")
        }

        let finalRelpath = try Self.normalizeCloudRunRelpath(
            presigned.relpath.trimmed.nilIfEmpty ?? relpath,
            runID: runID
        )
        let committed: CloudCommitUploadResponse = try await client.post(
            Self.pathComponentPath(["v1", "runs", runID, "uploads", "commit"]),
            body: CloudCommitUploadRequest(
                inputID: presigned.inputID,
                relpath: finalRelpath,
                objectKey: presigned.objectKey,
                sha256: sha256,
                sizeBytes: attachment.data.count,
                contentType: uploadContentType
            )
        )
        let committedRelpath = try Self.normalizeCloudRunRelpath(
            committed.relpath?.trimmed.nilIfEmpty ?? finalRelpath,
            runID: runID
        )
        let attachmentID = committed.attachment?.id
            ?? committed.inputID?.trimmed.nilIfEmpty
            ?? presigned.inputID
        recordAttachmentRelpath(committedRelpath, for: sessionID, attachmentID: attachmentID)

        if var returned = committed.attachment {
            if returned.serverPath?.trimmed.isEmpty ?? true {
                returned.serverPath = "/workspace/\(committedRelpath)"
            }
            if returned.uri?.trimmed.isEmpty ?? true {
                returned.uri = try Self.cloudRunFilePath(runID: runID, relpath: committedRelpath)
            }
            return returned
        }
        return Attachment(
            id: attachmentID,
            name: attachment.name,
            mimeType: committed.contentType?.trimmed.nilIfEmpty ?? uploadContentType,
            size: committed.sizeBytes ?? attachment.data.count,
            uri: try Self.cloudRunFilePath(runID: runID, relpath: committedRelpath),
            serverPath: "/workspace/\(committedRelpath)"
        )
    }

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

    func sessionFile(sessionID: String, path: String) async throws -> SessionFileRead {
        let (data, cleanRelpath) = try await fetchCloudRunFileData(sessionID: sessionID, path: path)
        let truncated = data.count > Self.filePreviewReadLimit
        let sample = truncated ? data.prefix(Self.filePreviewReadLimit) : data[...]
        var isBinary = sample.contains(0)
        var content: String?
        if !isBinary {
            if let decoded = String(bytes: sample, encoding: .utf8) {
                content = decoded
            } else {
                isBinary = true
            }
        }
        return SessionFileRead(
            path: "/workspace/\(cleanRelpath)",
            relativePath: cleanRelpath,
            content: isBinary ? nil : content,
            size: data.count,
            binary: isBinary,
            truncated: truncated
        )
    }

    func attachmentData(sessionID: String, attachmentID: String) async throws -> Data {
        if let relpath = state.withLock({ $0.attachmentRelpathByID[Self.attachmentKey(sessionID: sessionID, attachmentID: attachmentID)] }) {
            return try await sessionFileData(sessionID: sessionID, path: relpath)
        }
        let trimmed = attachmentID.trimmed
        if trimmed.contains("/") || trimmed.contains(".") {
            return try await sessionFileData(sessionID: sessionID, path: trimmed)
        }
        throw APIError.http(status: 404, message: "Attachment not found.")
    }

    func sessionFileData(sessionID: String, path: String) async throws -> Data {
        try await fetchCloudRunFileData(sessionID: sessionID, path: path).data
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

    private func fetchCloudRunFileData(sessionID: String, path: String) async throws -> (data: Data, relpath: String) {
        let runID = await resolveRunID(for: sessionID)
        let cleanRelpath = try Self.normalizeCloudRunRelpath(path, runID: runID)
        let ticket = await ensureFreshResourceTicket()
        do {
            let data = try await fetchRunFileBytes(runID: runID, relpath: cleanRelpath, ticket: ticket)
            return (data, cleanRelpath)
        } catch let APIError.http(status, _) where status == 401 {
            let refreshed = await refreshResourceTicket()
            guard refreshed != ticket else {
                throw APIError.http(status: 401, message: "File preview authorization expired.")
            }
            let data = try await fetchRunFileBytes(runID: runID, relpath: cleanRelpath, ticket: refreshed)
            return (data, cleanRelpath)
        }
    }

    private func fetchRunFileBytes(runID: String, relpath: String, ticket: String?) async throws -> Data {
        let basePath = try Self.cloudRunFilePath(runID: runID, relpath: relpath)
        let path: String
        if let ticket, !ticket.isEmpty {
            path = Self.queryPath(basePath, queryItems: [URLQueryItem(name: "ticket", value: ticket)])
        } else {
            path = basePath
        }
        let request = try client.makeRequest(path: path, method: "GET", accept: "*/*")
        let (data, response) = try await client.session.backendData(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if (200..<300).contains(http.statusCode) {
            return data
        }
        if [301, 302, 303, 307, 308].contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location")?.trimmed,
           !location.isEmpty {
            let redirectURL = try resolveExternalURL(
                location,
                relativeTo: http.url ?? URL(string: client.baseURL),
                errorMessage: "File preview redirect URL must use HTTPS or loopback."
            )
            // Never forward Jaz Bearer credentials to a presigned object-store URL.
            var redirectRequest = URLRequest(url: redirectURL)
            redirectRequest.httpMethod = "GET"
            redirectRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let (finalData, finalResponse) = try await client.session.data(for: redirectRequest)
            guard let finalHTTP = finalResponse as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            guard (200..<300).contains(finalHTTP.statusCode) else {
                throw APIError.http(status: finalHTTP.statusCode, message: Self.httpErrorMessage(from: finalData, response: finalHTTP))
            }
            return finalData
        }
        throw APIError.http(status: http.statusCode, message: Self.httpErrorMessage(from: data, response: http))
    }

    private func resolveRunID(for threadID: String) async -> String {
        if let cached = state.withLock({ $0.runIDByThread[threadID] }) {
            return cached
        }
        if let detail: CloudThreadDetailResponse = try? await client.get(Self.pathComponentPath(["v1", "threads", threadID])) {
            recordThreadState(detail.thread)
            return detail.thread.runID?.trimmed.nilIfEmpty ?? detail.thread.id
        }
        return threadID
    }

    private func resolveExternalURL(_ raw: String, relativeTo base: URL?, errorMessage: String) throws -> URL {
        let trimmed = raw.trimmed
        guard !trimmed.isEmpty else {
            throw APIError.http(status: 502, message: errorMessage)
        }
        let resolved: URL?
        if trimmed.hasPrefix("/") {
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/\\") else {
                throw APIError.http(status: 502, message: errorMessage)
            }
            resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        } else {
            resolved = URL(string: trimmed)
        }
        guard let url = resolved,
              BackendSettings.isSecureConnection(url.absoluteString),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil
        else {
            throw APIError.http(status: 502, message: errorMessage)
        }
        return url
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

    private func recordAttachmentRelpath(_ relpath: String, for sessionID: String, attachmentID: String) {
        let key = Self.attachmentKey(sessionID: sessionID, attachmentID: attachmentID)
        state.withLock { $0.attachmentRelpathByID[key] = relpath }
    }

    private static func attachmentKey(sessionID: String, attachmentID: String) -> String {
        "\(sessionID)|\(attachmentID)"
    }

    static func normalizeUploadRelpath(_ rawName: String) throws -> String {
        let candidate = rawName.trimmed.isEmpty ? "attachment" : rawName
        return try normalizeCloudRunRelpath(candidate)
    }

    static func normalizeCloudRunRelpath(_ rawPath: String, runID: String? = nil) throws -> String {
        var value = rawPath.trimmed
        if value.lowercased().hasPrefix("file://") {
            value = String(value.dropFirst("file://".count))
            if let decoded = value.removingPercentEncoding {
                value = decoded
            }
        }
        if let url = URL(string: value),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            value = url.path
        }
        if let cut = value.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            value = String(value[..<cut])
        }
        value = value.replacingOccurrences(of: "\\", with: "/")
        if let runID, !runID.isEmpty {
            let escapedRunID = runID.addingPercentEncoding(
                withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
            ) ?? runID
            for prefix in ["/v1/runs/\(runID)/files/", "/v1/runs/\(escapedRunID)/files/"] {
                if value.hasPrefix(prefix) {
                    let remainder = String(value.dropFirst(prefix.count))
                    value = remainder.removingPercentEncoding ?? remainder
                    break
                }
            }
        }
        if value == "/workspace" {
            value = ""
        } else if value.hasPrefix("/workspace/") {
            value = String(value.dropFirst("/workspace/".count))
        }
        var parts: [String] = []
        for rawSegment in value.drop(while: { $0 == "/" }).split(separator: "/", omittingEmptySubsequences: false) {
            let segment = String(rawSegment)
            if segment.isEmpty || segment == "." {
                continue
            }
            if segment == ".." {
                guard !parts.isEmpty else {
                    throw APIError.http(status: 400, message: "Invalid file path.")
                }
                parts.removeLast()
                continue
            }
            parts.append(segment)
        }
        guard !parts.isEmpty else {
            throw APIError.http(status: 400, message: "File path is required.")
        }
        return parts.joined(separator: "/")
    }

    static func cloudRunFilePath(runID: String, relpath: String) throws -> String {
        let normalized = try normalizeCloudRunRelpath(relpath, runID: runID)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let encodedRun = runID.addingPercentEncoding(withAllowedCharacters: allowed) ?? runID
        let encodedPath = normalized
            .split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        return "/v1/runs/\(encodedRun)/files/\(encodedPath)"
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func httpErrorMessage(from data: Data, response: HTTPURLResponse) -> String {
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = body["error"] as? String,
           !error.isEmpty {
            return error
        }
        return "\(response.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))"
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
        state.withLock { state in
            state.statusByThread[thread.id] = CloudEventMapper.normalizeThreadStatus(thread.status)
            state.runIDByThread[thread.id] = thread.runID?.trimmed.nilIfEmpty ?? thread.id
            if let seq = thread.lastSeq, seq > (state.latestSeqByThread[thread.id] ?? 0) {
                state.latestSeqByThread[thread.id] = seq
            }
        }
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
