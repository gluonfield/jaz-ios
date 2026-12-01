import Foundation
import Observation

enum RepoActionKind: String, Hashable, Sendable {
    case createPullRequest
    case commit
    case push
    case merge
    case update
    case restore

    var busyLabel: String {
        switch self {
        case .createPullRequest: "Preparing pull request"
        case .commit: "Committing changes"
        case .push: "Pushing branch"
        case .merge: "Handing off branch"
        case .update: "Updating worktree"
        case .restore: "Restoring worktree"
        }
    }
}

struct RepoActionResult: Hashable, Sendable {
    var info: RepoInfo
    var moved: Bool
    var externalURL: URL?
    var message: String
}

@MainActor
@Observable
final class ThreadContextStore {
    private let connection: ConnectionStore

    private(set) var repoInfo: [String: RepoInfo] = [:]
    private(set) var sessionFiles: [String: SessionFileRead] = [:]
    /// The plugin views each thread has shown, latest first.
    private(set) var pluginViews: [String: [PluginView]] = [:]

    private(set) var loadingRepo: Set<String> = []
    private(set) var loadingFiles: Set<String> = []
    private(set) var repoActionBusy: [String: RepoActionKind] = [:]

    private(set) var repoErrors: [String: String] = [:]
    private(set) var fileErrors: [String: String] = [:]
    private(set) var repoActionErrors: [String: String] = [:]
    private(set) var repoActionMessages: [String: String] = [:]
    private var health: HealthResponse?

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        repoInfo = [:]
        sessionFiles = [:]
        pluginViews = [:]
        loadingRepo = []
        loadingFiles = []
        repoActionBusy = [:]
        repoErrors = [:]
        fileErrors = [:]
        repoActionErrors = [:]
        repoActionMessages = [:]
        health = nil
    }

    func loadRepoContext(sessionID: String, force: Bool = false) async {
        guard connection.supportsGitActions || connection.supportsGitChanges || connection.supportsCloudGitActions,
              force || repoInfo[sessionID] == nil else { return }
        guard let repository = connection.repository else {
            repoErrors[sessionID] = APIError.missingRepository.localizedDescription
            return
        }
        loadingRepo.insert(sessionID)
        defer { loadingRepo.remove(sessionID) }
        repoErrors[sessionID] = nil

        do {
            let info = try await repository.repoInfo(sessionID: sessionID)
            guard !Task.isCancelled, connection.repository === repository else { return }
            repoInfo[sessionID] = info
        } catch {
            guard !Task.isCancelled, connection.repository === repository else { return }
            repoErrors[sessionID] = error.localizedDescription
        }
    }

    func loadFile(sessionID: String, path: String, force: Bool = false) async {
        let trimmed = path.trimmed
        guard !trimmed.isEmpty else { return }
        let key = fileKey(sessionID: sessionID, path: trimmed)
        guard force || sessionFiles[key] == nil else { return }
        guard let repository = connection.repository else {
            fileErrors[key] = APIError.missingRepository.localizedDescription
            return
        }
        loadingFiles.insert(key)
        defer { loadingFiles.remove(key) }
        fileErrors[key] = nil
        do {
            sessionFiles[key] = try await repository.sessionFile(sessionID: sessionID, path: trimmed)
        } catch {
            fileErrors[key] = await fileReadErrorMessage(error, repository: repository)
        }
    }

    /// A failed read, or a server without plugin views, keeps the last list.
    func loadPluginViews(sessionID: String) async {
        guard connection.supportsPluginViews, let repository = connection.repository,
              let views = try? await repository.sessionPluginViews(sessionID: sessionID)
        else { return }
        pluginViews[sessionID] = views
    }

    func previewURL(for url: URL) async throws -> URL {
        guard let repository = connection.repository else { throw APIError.missingRepository }
        return try await repository.previewURL(for: url)
    }

    func runRepoAction(
        _ action: RepoActionKind,
        sessionID: String,
        message: String? = nil,
        repoSelector: String? = nil
    ) async -> RepoActionResult? {
        let allowed = connection.supportsGitActions
            || (connection.supportsCloudGitActions && (action == .push || action == .createPullRequest))
        guard allowed, repoActionBusy[sessionID] == nil else { return nil }
        guard let repository = connection.repository else {
            repoActionErrors[sessionID] = APIError.missingRepository.localizedDescription
            return nil
        }

        repoActionBusy[sessionID] = action
        repoActionErrors[sessionID] = nil
        repoActionMessages[sessionID] = nil
        defer { repoActionBusy[sessionID] = nil }

        do {
            let result: RepoActionResult
            switch action {
            case .createPullRequest:
                if connection.isCloud {
                    result = try await createCloudPullRequest(
                        sessionID: sessionID,
                        repoSelector: repoSelector,
                        repository: repository
                    )
                } else {
                    result = try await preparePullRequest(sessionID: sessionID, repository: repository)
                }
            case .commit:
                let info = try await repository.commitRepo(sessionID: sessionID, message: message)
                result = RepoActionResult(info: info, moved: false, externalURL: nil, message: "Changes committed.")
            case .push:
                let info = connection.isCloud
                    ? try await repository.pushRepoBranch(sessionID: sessionID, repo: repoSelector, commitMessage: message)
                    : try await repository.pushRepoBranch(sessionID: sessionID)
                result = RepoActionResult(info: info, moved: false, externalURL: nil, message: "Branch pushed.")
            case .merge:
                let merge = try await repository.mergeRepo(sessionID: sessionID)
                let moved = merge.moved ?? false
                result = RepoActionResult(
                    info: merge.info,
                    moved: moved,
                    externalURL: nil,
                    message: moved
                        ? "Handed off to \(merge.info.mainBranch ?? "main"); this thread now works in the main checkout."
                        : "Handed off to \(merge.info.mainBranch ?? "main"); the agent keeps working in its worktree."
                )
            case .update:
                let info = try await repository.mergeRepoFromMain(sessionID: sessionID)
                result = RepoActionResult(
                    info: info,
                    moved: false,
                    externalURL: nil,
                    message: "Updated from \(info.mainBranch ?? info.defaultBranch ?? "main")."
                )
            case .restore:
                let info = try await repository.restoreRepoWorktree(sessionID: sessionID)
                result = RepoActionResult(info: info, moved: false, externalURL: nil, message: "Worktree restored.")
            }

            repoInfo[sessionID] = result.info
            repoActionMessages[sessionID] = result.message
            await loadRepoContext(sessionID: sessionID, force: true)
            return result
        } catch {
            repoActionErrors[sessionID] = error.localizedDescription
            await loadRepoContext(sessionID: sessionID, force: true)
            return nil
        }
    }

    private func createCloudPullRequest(
        sessionID: String,
        repoSelector: String?,
        repository: any SessionRepository
    ) async throws -> RepoActionResult {
        let prResult = try await repository.createRepoPR(
            sessionID: sessionID,
            request: CloudRepoPRRequest(repo: repoSelector?.trimmed.nilIfEmpty)
        )
        let refreshed = (try? await repository.repoInfo(sessionID: sessionID))
            ?? repoInfo[sessionID]
            ?? RepoInfo(git: true)
        let message: String
        if let number = prResult.prNumber, number > 0 {
            message = "Pull request #\(number) ready."
        } else if prResult.connectRequired == true {
            message = "Opening GitHub to create pull request."
        } else {
            message = "Pull request ready."
        }
        return RepoActionResult(
            info: refreshed,
            moved: false,
            externalURL: prResult.destinationURL,
            message: message
        )
    }

    func fileKey(sessionID: String, path: String) -> String {
        "\(sessionID)|\(path.trimmed)"
    }

    private func fileReadErrorMessage(_ error: Error, repository: any SessionRepository) async -> String {
        if await unsupportedFileReader(error, repository: repository) {
            return "This backend does not expose server-side file reading. Restart or update the Jaz server, then try again."
        }
        return error.localizedDescription
    }

    private func unsupportedFileReader(_ error: Error, repository: any SessionRepository) async -> Bool {
        guard !connection.isCloud else { return false }
        guard case let APIError.http(status, message) = error,
              status == 404,
              message.trimmed.lowercased() == "not found"
        else { return false }

        do {
            let health = try await latestHealth(repository: repository)
            return health.capabilities?.sessionFileRead != true
        } catch {
            return false
        }
    }

    private func latestHealth(repository: any SessionRepository) async throws -> HealthResponse {
        if let health {
            return health
        }
        let health = try await repository.health()
        self.health = health
        return health
    }

    private func preparePullRequest(sessionID: String, repository: SessionRepository) async throws -> RepoActionResult {
        var info: RepoInfo
        if let current = repoInfo[sessionID] {
            info = current
        } else {
            info = try await repository.repoInfo(sessionID: sessionID)
        }
        if info.dirty == true {
            info = try await repository.commitRepo(sessionID: sessionID, message: nil)
        }
        if info.hasUpstream != true {
            info = try await repository.pushRepoBranch(sessionID: sessionID)
        }

        return RepoActionResult(
            info: info,
            moved: false,
            externalURL: pullRequestURL(for: info),
            message: "Pull request branch is ready."
        )
    }

    private func pullRequestURL(for info: RepoInfo) -> URL? {
        guard let webURL = info.webURL,
              let branch = info.branch?.trimmed,
              !branch.isEmpty
        else { return nil }

        let branchPath = branch.split(separator: "/").map { String($0).urlPathEscaped }.joined(separator: "/")
        if let defaultBranch = info.defaultBranch?.trimmed, !defaultBranch.isEmpty {
            let defaultPath = defaultBranch.split(separator: "/").map { String($0).urlPathEscaped }.joined(separator: "/")
            return URL(string: "\(webURL)/compare/\(defaultPath)...\(branchPath)?expand=1")
        }
        return URL(string: "\(webURL)/pull/new/\(branchPath)")
    }
}

extension String {
    var urlPathEscaped: String {
        addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self
    }
}
