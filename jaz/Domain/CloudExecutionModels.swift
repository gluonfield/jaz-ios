import Foundation

/// A GitHub repository configured on a Project (`repos` / `default_git_repos`).
nonisolated struct ProjectGitRepo: Codable, Hashable, Identifiable, Sendable {
    var repo: String
    var baseBranch: String?
    var mountDir: String?

    var id: String {
        let mount = mountDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return mount.isEmpty ? repo.lowercased() : "\(repo.lowercased()):\(mount)"
    }

    var shortName: String {
        repo.split(separator: "/").last.map(String.init) ?? repo
    }

    enum CodingKeys: String, CodingKey {
        case repo
        case baseBranch = "base_branch"
        case mountDir = "mount_dir"
    }
}

/// An owner-private paired-device folder attached to a Project (`local_folders` in Wave 3A).
/// Non-owners receive an empty list from the server so private paths never leak.
nonisolated struct ProjectLocalFolder: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var deviceID: String
    var path: String
    var label: String
    var isDefault: Bool
    var worktreeMode: String
    var repoSlug: String?

    var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    var worktreeBadge: String? {
        switch worktreeMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "lazy":
            "Worktree: lazy"
        case "always":
            "Worktree: always"
        default:
            nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case deviceID = "device_id"
        case path
        case label
        case isDefault = "is_default"
        case worktreeMode = "worktree_mode"
        case repoSlug = "repo_slug"
    }

    init(
        id: String,
        deviceID: String,
        path: String,
        label: String = "",
        isDefault: Bool = false,
        worktreeMode: String = "off",
        repoSlug: String? = nil
    ) {
        self.id = id
        self.deviceID = deviceID
        self.path = path
        self.label = label
        self.isDefault = isDefault
        self.worktreeMode = worktreeMode
        self.repoSlug = repoSlug
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPath = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        let decodedDeviceID = try container.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        let rawID = try container.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false ? rawID : nil) ?? "\(decodedDeviceID):\(decodedPath)"
        deviceID = decodedDeviceID
        path = decodedPath
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        worktreeMode = try container.decodeIfPresent(String.self, forKey: .worktreeMode) ?? "off"
        let rawSlug = try container.decodeIfPresent(String.self, forKey: .repoSlug)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        repoSlug = rawSlug?.isEmpty == false ? rawSlug : nil
    }
}

/// Repository input attached when creating a Cloud thread (`git_repos`).
nonisolated struct ThreadGitRepoInput: Codable, Hashable, Sendable {
    var repo: String
    var baseBranch: String?
    var branch: String?
    var mountDir: String?

    enum CodingKeys: String, CodingKey {
        case repo
        case baseBranch = "base_branch"
        case branch
        case mountDir = "mount_dir"
    }
}

/// Environment privacy scope returned by `GET /v1/environments`.
nonisolated enum CloudEnvironmentVisibility: String, Codable, Hashable, Sendable {
    case onlyMe = "only_me"
    case space = "space"
    case org = "org"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "org"
        self = CloudEnvironmentVisibility(rawValue: raw) ?? .org
    }

    var label: String {
        switch self {
        case .onlyMe:
            "Only me"
        case .space:
            "Project"
        case .org:
            "Workspace"
        }
    }
}

nonisolated struct CloudEnvironmentRepo: Codable, Hashable, Sendable {
    var repo: String
    var branch: String?
    var mountDir: String?

    enum CodingKeys: String, CodingKey {
        case repo
        case baseBranch = "base_branch"
        case branch
        case mountDir = "mount_dir"
    }

    init(repo: String, branch: String? = nil, mountDir: String? = nil) {
        self.repo = repo
        self.branch = branch
        self.mountDir = mountDir
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        let decodedBase = try container.decodeIfPresent(String.self, forKey: .baseBranch)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedBranch = try container.decodeIfPresent(String.self, forKey: .branch)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        branch = (decodedBase?.isEmpty == false ? decodedBase : nil)
            ?? (decodedBranch?.isEmpty == false ? decodedBranch : nil)
        mountDir = try container.decodeIfPresent(String.self, forKey: .mountDir)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(repo, forKey: .repo)
        try container.encodeIfPresent(branch, forKey: .baseBranch)
        try container.encodeIfPresent(mountDir, forKey: .mountDir)
    }
}

nonisolated struct CloudEnvironmentPublish: Codable, Hashable, Sendable {
    var version: Int64?
    var revision: Int64?
    var status: String?
    var error: String?
    var snapshotStatus: String?

    enum CodingKeys: String, CodingKey {
        case version
        case revision
        case status
        case error
        case snapshotStatus = "snapshot_status"
    }
}

/// Summary of a Cloud sandbox environment returned by `GET /v1/environments`.
nonisolated struct CloudEnvironment: Codable, Identifiable, Hashable, Sendable {
    static let defaultID = "default"
    static let defaultName = "Default environment"

    var id: String
    var name: String
    var description: String?
    var visibility: CloudEnvironmentVisibility
    var spaceID: String?
    var ownerUserID: String?
    var canEdit: Bool
    var publishedVersion: Int64?
    var repos: [CloudEnvironmentRepo]
    var allowsRepoSelection: Bool
    var missingUserSecrets: [String]?
    var publish: CloudEnvironmentPublish?
    var disabled: Bool
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case visibility
        case spaceID = "space_id"
        case ownerUserID = "owner_user_id"
        case canEdit = "can_edit"
        case publishedVersion = "published_version"
        case repos
        case allowsRepoSelection = "allows_repo_selection"
        case missingUserSecrets = "missing_user_secrets"
        case publish
        case disabled
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        name: String,
        description: String? = nil,
        visibility: CloudEnvironmentVisibility = .org,
        spaceID: String? = nil,
        ownerUserID: String? = nil,
        canEdit: Bool = false,
        publishedVersion: Int64? = nil,
        repos: [CloudEnvironmentRepo] = [],
        allowsRepoSelection: Bool = false,
        missingUserSecrets: [String]? = nil,
        publish: CloudEnvironmentPublish? = nil,
        disabled: Bool = false,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.visibility = visibility
        self.spaceID = spaceID
        self.ownerUserID = ownerUserID
        self.canEdit = canEdit
        self.publishedVersion = publishedVersion
        self.repos = repos
        self.allowsRepoSelection = allowsRepoSelection
        self.missingUserSecrets = missingUserSecrets
        self.publish = publish
        self.disabled = disabled
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? Self.defaultName
        description = try container.decodeIfPresent(String.self, forKey: .description)
        visibility = try container.decodeIfPresent(CloudEnvironmentVisibility.self, forKey: .visibility) ?? .org
        let rawSpace = try container.decodeIfPresent(String.self, forKey: .spaceID)
        spaceID = rawSpace?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawSpace : nil
        ownerUserID = try container.decodeIfPresent(String.self, forKey: .ownerUserID)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit) ?? false
        publishedVersion = try container.decodeIfPresent(Int64.self, forKey: .publishedVersion)
        repos = try container.decodeIfPresent([CloudEnvironmentRepo].self, forKey: .repos) ?? []
        let decodedAllows = try container.decodeIfPresent(Bool.self, forKey: .allowsRepoSelection)
        allowsRepoSelection = decodedAllows ?? (id == Self.defaultID)
        missingUserSecrets = try container.decodeIfPresent([String].self, forKey: .missingUserSecrets)
        publish = try container.decodeIfPresent(CloudEnvironmentPublish.self, forKey: .publish)
        disabled = try container.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var isDefault: Bool {
        id == Self.defaultID
    }

    var isStartable: Bool {
        !disabled && (isDefault || (publishedVersion ?? 0) > 0)
    }

    var summaryLine: String {
        if let trimmed = description?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        return repos
            .map { $0.repo.split(separator: "/").last.map(String.init) ?? $0.repo }
            .joined(separator: ", ")
    }

    /// Mirrors desktop's `environmentFitsSpace`: an `only_me` environment is allowed
    /// only in private threads or private projects; a `space` environment is allowed
    /// only in its owning project; an `org` environment fits any project.
    func fits(projectVisibility: ProjectVisibility?, projectID: String?) -> Bool {
        switch visibility {
        case .space:
            guard let projectID, !projectID.isEmpty else { return false }
            return spaceID == projectID
        case .org:
            return true
        case .onlyMe:
            return projectVisibility == nil || projectVisibility == .private
        }
    }
}

nonisolated struct CloudEnvironmentsResponse: Decodable, Sendable {
    var environments: [CloudEnvironment]?
}

/// Resolution result mirroring desktop's `resolveThreadEnvironment`.
nonisolated struct ResolvedThreadEnvironment: Equatable, Sendable {
    /// Non-default environment that will run, when resolved.
    var environment: CloudEnvironment?
    /// Explicit `environment_id` to send in `POST /v1/threads`; `nil` lets the server resolve defaults.
    var requestID: String?
    /// Whether thread-level GitHub repositories can be picked for this environment.
    var picksRepos: Bool

    static func resolve(
        environments: [CloudEnvironment],
        chosenID: String?,
        project: JazProject?
    ) -> ResolvedThreadEnvironment {
        let usable = environments.filter { env in
            !env.isDefault
                && env.isStartable
                && env.fits(projectVisibility: project?.visibilityKind, projectID: project?.id)
        }
        let normalizedChosen = chosenID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedChosen, !normalizedChosen.isEmpty {
            if let chosen = usable.first(where: { $0.id == normalizedChosen }) {
                return ResolvedThreadEnvironment(
                    environment: chosen,
                    requestID: chosen.id,
                    picksRepos: chosen.allowsRepoSelection
                )
            }
            if normalizedChosen == CloudEnvironment.defaultID {
                return ResolvedThreadEnvironment(
                    environment: nil,
                    requestID: CloudEnvironment.defaultID,
                    picksRepos: true
                )
            }
        }
        let projectEnvID = project?.defaultEnvironmentID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let projectEnvID, !projectEnvID.isEmpty,
           let inherited = usable.first(where: { $0.id == projectEnvID }) {
            return ResolvedThreadEnvironment(
                environment: inherited,
                requestID: nil,
                picksRepos: inherited.allowsRepoSelection
            )
        }
        return ResolvedThreadEnvironment(
            environment: nil,
            requestID: nil,
            picksRepos: projectEnvID?.isEmpty ?? true
        )
    }
}

/// A folder grant exposed by a paired machine (`folder_grants`).
nonisolated struct CloudMachineFolderGrant: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var rootPath: String?
    var mode: String?
    var label: String?

    var displayName: String {
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        if let rootPath = rootPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rootPath.isEmpty {
            return rootPath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? rootPath
        }
        return id
    }

    var isReadOnly: Bool {
        mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ro"
    }

    enum CodingKeys: String, CodingKey {
        case id
        case rootPath = "root_path"
        case mode
        case label
    }
}

/// An owner-private paired machine returned by `GET /v1/machines`.
nonisolated struct CloudMachine: Codable, Identifiable, Hashable, Sendable {
    var deviceID: String
    var displayName: String
    var platform: String?
    var online: Bool
    var folderGrants: [CloudMachineFolderGrant]
    var lastSeenAt: String?

    var id: String { deviceID }

    var label: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? deviceID : trimmed
    }

    var platformSymbol: String {
        switch platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "darwin", "macos":
            "laptopcomputer"
        case "windows":
            "desktopcomputer"
        case "linux":
            "server.rack"
        default:
            "desktopcomputer"
        }
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case displayName = "display_name"
        case platform
        case online
        case folderGrants = "folder_grants"
        case lastSeenAt = "last_seen_at"
    }

    init(
        deviceID: String,
        displayName: String,
        platform: String? = nil,
        online: Bool = false,
        folderGrants: [CloudMachineFolderGrant] = [],
        lastSeenAt: String? = nil
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.platform = platform
        self.online = online
        self.folderGrants = folderGrants
        self.lastSeenAt = lastSeenAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? deviceID
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? false
        folderGrants = (try? container.decodeIfPresent([CloudMachineFolderGrant].self, forKey: .folderGrants)) ?? []
        lastSeenAt = try container.decodeIfPresent(String.self, forKey: .lastSeenAt)
    }
}

nonisolated struct CloudMachinesResponse: Decodable, Sendable {
    var machines: [CloudMachine]?
}

/// Execution target chosen for a Cloud thread (`Cloud` sandbox vs paired machine).
nonisolated enum CloudExecutionTarget: Hashable, Sendable {
    case cloud
    case machine(deviceID: String, grantID: String?)

    var executorTargetWire: String? {
        switch self {
        case .cloud:
            nil
        case let .machine(deviceID, _):
            "device:\(deviceID)"
        }
    }

    var deviceID: String? {
        if case let .machine(deviceID, _) = self {
            return deviceID
        }
        return nil
    }

    var deviceGrantID: String? {
        if case let .machine(_, grantID) = self {
            return grantID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? grantID : nil
        }
        return nil
    }

    var isMachine: Bool {
        deviceID != nil
    }
}

/// GitHub repository returned by `GET /v1/github/repos`.
nonisolated struct CloudGitHubRepo: Codable, Identifiable, Hashable, Sendable {
    var installationID: Int64?
    var scope: String?
    var repoID: Int64?
    var fullName: String
    var defaultBranch: String
    var isPrivate: Bool
    var archived: Bool
    var htmlURL: String?

    var id: String { fullName.lowercased() }

    var shortName: String {
        fullName.split(separator: "/").last.map(String.init) ?? fullName
    }

    enum CodingKeys: String, CodingKey {
        case installationID = "installation_id"
        case scope
        case repoID = "repo_id"
        case fullName = "full_name"
        case defaultBranch = "default_branch"
        case isPrivate = "private"
        case archived
        case htmlURL = "html_url"
    }

    init(
        installationID: Int64? = nil,
        scope: String? = nil,
        repoID: Int64? = nil,
        fullName: String,
        defaultBranch: String = "main",
        isPrivate: Bool = false,
        archived: Bool = false,
        htmlURL: String? = nil
    ) {
        self.installationID = installationID
        self.scope = scope
        self.repoID = repoID
        self.fullName = fullName
        self.defaultBranch = defaultBranch
        self.isPrivate = isPrivate
        self.archived = archived
        self.htmlURL = htmlURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        installationID = try container.decodeIfPresent(Int64.self, forKey: .installationID)
        scope = try container.decodeIfPresent(String.self, forKey: .scope)
        repoID = try container.decodeIfPresent(Int64.self, forKey: .repoID)
        fullName = try container.decode(String.self, forKey: .fullName)
        defaultBranch = try container.decodeIfPresent(String.self, forKey: .defaultBranch) ?? "main"
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        htmlURL = try container.decodeIfPresent(String.self, forKey: .htmlURL)
    }
}

nonisolated struct CloudGitHubReposResponse: Decodable, Sendable {
    var repos: [CloudGitHubRepo]?
    var userLinked: Bool?
    var connectRequired: Bool?
    var connectLink: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case repos
        case userLinked = "user_linked"
        case connectRequired = "connect_required"
        case connectLink = "connect_link"
        case error
    }
}

nonisolated struct CloudGitHubReposResult: Equatable, Sendable {
    var repos: [CloudGitHubRepo]
    var userLinked: Bool
    var connectRequired: Bool
    var connectLink: String?
    var notice: String?

    static let empty = CloudGitHubReposResult(
        repos: [],
        userLinked: false,
        connectRequired: false,
        connectLink: nil,
        notice: nil
    )
}

// MARK: - Cloud Git Push & Pull Request Payloads

nonisolated struct CloudRepoPushRequest: Encodable, Sendable {
    var repo: String?
    var mountDir: String?
    var branch: String?
    var commitMessage: String?

    enum CodingKeys: String, CodingKey {
        case repo
        case mountDir = "mount_dir"
        case branch
        case commitMessage = "commit_message"
    }
}

nonisolated struct CloudRepoPushResponse: Decodable, Equatable, Sendable {
    var ok: Bool?
    var repo: String?
    var mountDir: String?
    var branch: String?
    var headSHA: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case repo
        case mountDir = "mount_dir"
        case branch
        case headSHA = "head_sha"
    }
}

nonisolated struct CloudRepoPRRequest: Encodable, Equatable, Sendable {
    var repo: String?
    var mountDir: String?
    var title: String?
    var body: String?
    var head: String?
    var base: String?
    var draft: Bool?

    enum CodingKeys: String, CodingKey {
        case repo
        case mountDir = "mount_dir"
        case title
        case body
        case head
        case base
        case draft
    }
}

nonisolated struct CloudRepoPRResult: Decodable, Equatable, Sendable {
    var repo: String?
    var mountDir: String?
    var prNumber: Int?
    var prURL: String?
    var prState: String?
    var connectRequired: Bool?
    var connectLink: String?
    var compareURL: String?

    var destinationURL: URL? {
        if let prURL, !prURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let url = URL(string: prURL) {
            return url
        }
        if let compareURL, !compareURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let url = URL(string: compareURL) {
            return url
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case repo
        case mountDir = "mount_dir"
        case prNumber = "pr_number"
        case prURL = "pr_url"
        case prState = "pr_state"
        case connectRequired = "connect_required"
        case connectLink = "connect_link"
        case compareURL = "compare_url"
    }
}
