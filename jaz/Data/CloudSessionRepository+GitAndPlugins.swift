import Foundation

private struct GitHubPluginStatus: Decodable {
    let configured: Bool
    let userLinked: Bool
    let githubLogin: String?

    enum CodingKeys: String, CodingKey {
        case configured
        case userLinked = "user_linked"
        case githubLogin = "github_login"
    }

    /// GitHub as desktop lists it: Cloud's catalog leaves it out, and its
    /// accounts carry no login.
    func plugin(linkedAs accountIDs: [String]) -> Plugin {
        let login = githubLogin?.nilIfEmpty.map { "@" + $0 } ?? "GitHub"
        return Plugin(
            name: "github", displayName: "GitHub",
            description: "Browse repositories, push branches, and open pull requests in Cloud threads",
            category: "developer_tools", keywords: ["git", "repository", "pull request", "code"], origin: "builtin",
            auth: .init(
                kind: "oauth", status: configured ? "available" : "unavailable", connected: userLinked,
                reason: configured ? nil : "GitHub is not configured for this Jaz Cloud deployment yet.",
                accounts: accountIDs.map { .init(id: $0, alias: login) }
            ),
            installed: true, enabled: true
        )
    }
}

private struct CloudConnectorAccounts: Decodable {
    struct Account: Decodable {
        let id: String
        let serverID: String

        enum CodingKeys: String, CodingKey {
            case id
            case serverID = "server_id"
        }
    }

    let connectors: [Account]?
}

extension CloudSessionRepository {
    // MARK: - Plugins

    func plugins() async throws -> [Plugin] {
        do {
            let response: PluginCatalog = try await client.get("/v1/plugins")
            var plugins = response.plugins
            if capabilities?.github == true, !plugins.contains(where: { $0.id == "github" }),
               let github = try? await gitHubPlugin() {
                plugins.append(github)
            }
            return plugins
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    private func gitHubPlugin() async throws -> Plugin {
        let status: GitHubPluginStatus = try await client.get("/v1/github/status")
        guard status.userLinked else { return status.plugin(linkedAs: []) }
        let linked: CloudConnectorAccounts = try await client.get("/v1/connectors")
        return status.plugin(linkedAs: (linked.connectors ?? []).filter { $0.serverID == "github" }.map(\.id))
    }

    func pluginPage(name: String) async throws -> PluginPage {
        try await client.get(Self.pathComponentPath(["v1", "plugins", name, "page"]))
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
