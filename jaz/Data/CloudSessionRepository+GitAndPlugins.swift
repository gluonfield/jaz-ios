import Foundation

extension CloudSessionRepository {
    // MARK: - Bot Side Chats

    func botSideChats(botID: String) async throws -> [JazSession] {
        let activity: BotActivityResponse
        do {
            activity = try await botActivity(botID: botID)
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }

        var seen: Set<String> = []
        var sessions: [JazSession] = []

        func appendSideChat(_ item: BotActivityItem) {
            guard item.kind == .sideChat,
                  let threadID = item.threadID?.trimmed.nilIfEmpty,
                  seen.insert(threadID).inserted
            else { return }
            let normalizedStatus = item.isRunning
                ? "running"
                : CloudModelMapping.normalizeThreadStatus(item.status ?? "idle")
            sessions.append(JazSession(
                id: threadID,
                slug: threadID,
                title: item.title.trimmed.nilIfEmpty,
                parentID: botID,
                status: normalizedStatus,
                error: nil,
                archived: false,
                pinned: nil,
                runtime: "acp",
                runtimeRef: nil,
                modelProvider: nil,
                model: nil,
                reasoningEffort: nil,
                usage: nil,
                queuedMessages: nil,
                createdAt: item.at,
                updatedAt: item.at,
                lastAttentionAt: item.at
            ))
        }

        for item in activity.items ?? [] {
            appendSideChat(item)
        }
        for children in (activity.started ?? [:]).values {
            for item in children {
                appendSideChat(item)
            }
        }
        return sessions
    }

    // MARK: - Plugin Pages

    func plugins() async throws -> [Plugin] {
        do {
            let response: InstalledPlugins = try await client.get("/v1/plugins")
            return response.plugins.filter { $0.installed != false && $0.enabled != false }
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func pluginPage(name: String) async throws -> PluginPage {
        try await client.get(Self.pathComponentPath(["v1", "plugins", name, "page"]))
    }

    // MARK: - Thread Plugin Views

    func sessionPluginViews(sessionID: String) async throws -> [PluginView] {
        do {
            let response: SessionPluginViews = try await client.get(Self.threadPath(sessionID, "plugin-views"))
            return response.pluginViews ?? []
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func openPluginView(sessionID: String, request: OpenPluginViewRequest) async throws -> PluginView {
        try await client.post(Self.threadPath(sessionID, "plugin-views"), body: request)
    }

    func pluginViewState(sessionID: String, view: PluginView) async throws -> JSONValue {
        do {
            return try await client.get(Self.pluginViewStatePath(sessionID: sessionID, view: view))
        } catch let error as APIError where Self.isMissingRoute(error) {
            return .null
        }
    }

    func savePluginViewState(sessionID: String, view: PluginView, state: JSONValue) async throws {
        try await client.send(Self.pluginViewStatePath(sessionID: sessionID, view: view), method: "PUT", body: state)
    }

    private static func pluginViewStatePath(sessionID: String, view: PluginView) -> String {
        queryPath(threadPath(sessionID, "plugin-views", "state"), queryItems: view.stateQueryItems)
    }

    // MARK: - Cloud Git Reads, Push & Pull Request

    func repoInfo(sessionID: String) async throws -> RepoInfo {
        struct Status: Decodable {
            var repos: [RepoAttachment]
        }
        let status: Status = try await repoRead(sessionID, "repo")
        return RepoInfo(git: !status.repos.isEmpty, repos: status.repos)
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

    private var supportsCloudGit: Bool {
        capabilities?.gitDiff == true || capabilities?.github == true
    }

    private func repoRead<Value: Decodable>(_ id: String, _ suffix: String..., query: [URLQueryItem] = []) async throws -> Value {
        guard supportsCloudGit else {
            throw APIError.unsupported("Git changes are unavailable on this server.")
        }
        let path = Self.pathComponentPath(["v1", "threads", id] + suffix)
        return try await client.get(Self.queryPath(path, queryItems: query))
    }

    func commitRepo(sessionID: String, message: String?) async throws -> RepoInfo {
        throw APIError.unsupported("Local git commit isn't used on Cloud threads; push commits pending changes automatically.")
    }

    func mergeRepo(sessionID: String) async throws -> RepoMergeResult {
        throw APIError.unsupported("Local worktree hand-off isn't available on Cloud threads.")
    }

    func mergeRepoFromMain(sessionID: String) async throws -> RepoInfo {
        throw APIError.unsupported("Local worktree update isn't available on Cloud threads.")
    }

    func restoreRepoWorktree(sessionID: String) async throws -> RepoInfo {
        throw APIError.unsupported("Local worktree restore isn't available on Cloud threads.")
    }

    func pushRepoBranch(sessionID: String) async throws -> RepoInfo {
        try await pushRepoBranch(sessionID: sessionID, repo: nil, commitMessage: nil)
    }

    func pushRepoBranch(sessionID: String, repo: String?, commitMessage: String?) async throws -> RepoInfo {
        guard supportsCloudGit else {
            throw APIError.unsupported("Git push is unavailable on this server.")
        }
        let body = CloudRepoPushRequest(
            repo: repo?.trimmed.nilIfEmpty,
            mountDir: nil,
            branch: nil,
            commitMessage: commitMessage?.trimmed.nilIfEmpty
        )
        let pushed: CloudRepoPushResponse
        do {
            pushed = try await client.post(
                Self.threadPath(sessionID, "repo", "push"),
                body: body
            )
        } catch let APIError.http(status, message) where status == 428 {
            throw APIError.http(
                status: 428,
                message: message.trimmed.nilIfEmpty ?? "Connect your GitHub account in Plugins before pushing."
            )
        }
        if let refreshed = try? await repoInfo(sessionID: sessionID) {
            return refreshed
        }
        return RepoInfo(
            git: true,
            branch: pushed.branch,
            repo: pushed.repo,
            mountDir: pushed.mountDir,
            head: pushed.headSHA,
            attached: true
        )
    }

    func createRepoPR(sessionID: String, request: CloudRepoPRRequest) async throws -> CloudRepoPRResult {
        guard supportsCloudGit else {
            throw APIError.unsupported("Pull request creation is unavailable on this server.")
        }
        return try await client.post(
            Self.threadPath(sessionID, "repo", "pr"),
            body: request
        )
    }
}
