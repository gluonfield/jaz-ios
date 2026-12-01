import Foundation

nonisolated enum ProjectRole: String, Codable, Hashable, Sendable {
    case admin
    case member
    case viewer

    init(raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "admin":
            self = .admin
        case "viewer":
            self = .viewer
        default:
            self = .member
        }
    }

    var displayLabel: String {
        switch self {
        case .admin:
            "Admin"
        case .member:
            "Member"
        case .viewer:
            "View only"
        }
    }
}

nonisolated enum ProjectVisibility: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case `private` = "private"
    case selected = "selected"
    case team = "team"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .private:
            "Private"
        case .selected:
            "Specific people"
        case .team:
            "Everyone"
        }
    }

    var systemImage: String {
        switch self {
        case .private:
            "lock"
        case .selected:
            "person.badge.plus"
        case .team:
            "person.2"
        }
    }

    func description(workspaceName: String?) -> String {
        switch self {
        case .private:
            return "Only you"
        case .selected:
            return "You and the people you add"
        case .team:
            let name = workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty {
                return "All members of \(name)"
            }
            return "All members of this workspace"
        }
    }
}

nonisolated struct ProjectMember: Codable, Identifiable, Hashable, Sendable {
    var userID: String
    var email: String?
    var displayName: String?
    var role: String?

    var id: String { userID }

    var label: String {
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            return email
        }
        return userID
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case email
        case displayName = "display_name"
        case role
    }
}

nonisolated struct CloudOrgMember: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var email: String
    var displayName: String?
    var role: String?
    var status: String?

    var label: String {
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return email.isEmpty ? id : email
    }

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case role
        case status
    }
}

nonisolated struct CloudOrgMembersResponse: Decodable, Sendable {
    var members: [CloudOrgMember]?
}

/// Canonical unified Project record served identically by both Local Jaz and Jaz Cloud
/// on `/v1/spaces`, with a clean fallback marker for older Local servers exposing only `/v1/projects`.
nonisolated struct JazProject: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var orgID: String?
    var name: String
    var description: String
    var starred: Bool
    var archived: Bool
    var paused: Bool
    var coordinatorBotID: String?
    var defaultModel: String
    var visibility: String
    var createdBy: String?
    var canEdit: Bool?
    var role: ProjectRole?
    var defaultEnvironmentID: String?
    var repos: [ProjectGitRepo]?
    var defaultGitRepos: [ProjectGitRepo]?
    var localFolders: [ProjectLocalFolder]?
    var memberCount: Int?
    var fileCount: Int?
    var members: [ProjectMember]?
    var createdAt: String?
    var updatedAt: String?
    var isLegacyFolder: Bool
    var legacyFolderPath: String?
    var legacyGit: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case name
        case description
        case starred
        case archived
        case paused
        case coordinatorBotID = "coordinator_bot_id"
        case defaultModel = "default_model"
        case visibility
        case createdBy = "created_by"
        case canEdit = "can_edit"
        case role
        case defaultEnvironmentID = "default_environment_id"
        case repos
        case defaultGitRepos = "default_git_repos"
        case localFolders = "local_folders"
        case memberCount = "member_count"
        case fileCount = "file_count"
        case members
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case isLegacyFolder = "_legacy_folder"
        case legacyFolderPath = "_legacy_folder_path"
        case legacyGit = "_legacy_git"
    }

    init(
        id: String,
        orgID: String? = nil,
        name: String,
        description: String = "",
        starred: Bool = false,
        archived: Bool = false,
        paused: Bool = false,
        coordinatorBotID: String? = nil,
        defaultModel: String = "",
        visibility: String = "team",
        createdBy: String? = nil,
        canEdit: Bool? = nil,
        role: ProjectRole? = nil,
        defaultEnvironmentID: String? = nil,
        repos: [ProjectGitRepo]? = nil,
        defaultGitRepos: [ProjectGitRepo]? = nil,
        localFolders: [ProjectLocalFolder]? = nil,
        memberCount: Int? = nil,
        fileCount: Int? = nil,
        members: [ProjectMember]? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        isLegacyFolder: Bool = false,
        legacyFolderPath: String? = nil,
        legacyGit: Bool = false
    ) {
        self.id = id
        self.orgID = orgID
        self.name = name
        self.description = description
        self.starred = starred
        self.archived = archived
        self.paused = paused
        self.coordinatorBotID = coordinatorBotID
        self.defaultModel = defaultModel
        self.visibility = visibility
        self.createdBy = createdBy
        self.canEdit = canEdit
        self.role = role
        self.defaultEnvironmentID = defaultEnvironmentID
        self.repos = repos
        self.defaultGitRepos = defaultGitRepos
        self.localFolders = localFolders
        self.memberCount = memberCount
        self.fileCount = fileCount
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLegacyFolder = isLegacyFolder
        self.legacyFolderPath = legacyFolderPath
        self.legacyGit = legacyGit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Project"
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        starred = try container.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        let rawCoordinator = try container.decodeIfPresent(String.self, forKey: .coordinatorBotID)
        coordinatorBotID = rawCoordinator?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawCoordinator : nil
        defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel) ?? ""
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility) ?? "team"
        createdBy = try container.decodeIfPresent(String.self, forKey: .createdBy)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit)
        if let rawRole = try container.decodeIfPresent(String.self, forKey: .role),
           !rawRole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            role = ProjectRole(raw: rawRole)
        } else {
            role = nil
        }
        let rawEnv = try container.decodeIfPresent(String.self, forKey: .defaultEnvironmentID)
        defaultEnvironmentID = rawEnv?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawEnv : nil
        repos = try container.decodeIfPresent([ProjectGitRepo].self, forKey: .repos)
        defaultGitRepos = try container.decodeIfPresent([ProjectGitRepo].self, forKey: .defaultGitRepos)
        localFolders = try container.decodeIfPresent([ProjectLocalFolder].self, forKey: .localFolders)
        memberCount = try container.decodeIfPresent(Int.self, forKey: .memberCount)
        fileCount = try container.decodeIfPresent(Int.self, forKey: .fileCount)
        members = try container.decodeIfPresent([ProjectMember].self, forKey: .members)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        isLegacyFolder = try container.decodeIfPresent(Bool.self, forKey: .isLegacyFolder) ?? false
        legacyFolderPath = try container.decodeIfPresent(String.self, forKey: .legacyFolderPath)
        legacyGit = try container.decodeIfPresent(Bool.self, forKey: .legacyGit) ?? false
    }

    static func fromLegacyFolder(_ project: Project) -> JazProject {
        JazProject(
            id: project.path,
            name: project.name,
            visibility: "private",
            canEdit: true,
            role: .admin,
            isLegacyFolder: true,
            legacyFolderPath: project.path,
            legacyGit: project.git
        )
    }

    var effectiveRole: ProjectRole {
        if let role {
            return role
        }
        if canEdit == true {
            return .admin
        }
        return .member
    }

    var isViewer: Bool {
        effectiveRole == .viewer
    }

    /// Project admins can edit settings, star, archive, delete, and edit instructions.
    var canManage: Bool {
        !isLegacyFolder && !isViewer && (effectiveRole == .admin || canEdit == true)
    }

    /// Admins and members can start/file chats, edit project memory, and manage files; viewers are read-only.
    var canContribute: Bool {
        !isViewer
    }

    var canEditInstructions: Bool {
        canManage
    }

    var canEditMemory: Bool {
        !isLegacyFolder && canContribute
    }

    var canEditFiles: Bool {
        !isLegacyFolder && canContribute
    }

    var visibilityKind: ProjectVisibility {
        ProjectVisibility(rawValue: visibility.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .private
    }

    /// Canonical Wave 3A project repositories (`repos`), falling back to legacy `default_git_repos`.
    var effectiveRepos: [ProjectGitRepo] {
        if let repos, !repos.isEmpty {
            return repos
        }
        return defaultGitRepos ?? []
    }

    /// Owner-private paired-device folders attached to this project (`local_folders`).
    var effectiveLocalFolders: [ProjectLocalFolder] {
        localFolders ?? []
    }

    /// Parses `"agent/model"` into `(agent, model)` matching Desktop's `splitDefaultModel`.
    var parsedDefaultModel: (agent: String, model: String)? {
        let trimmed = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.firstIndex(of: "/"), slash > trimmed.startIndex else {
            return nil
        }
        let agent = String(trimmed[..<slash]).trimmingCharacters(in: .whitespacesAndNewlines)
        let model = String(trimmed[trimmed.index(after: slash)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !agent.isEmpty, !model.isEmpty else {
            return nil
        }
        return (agent, model)
    }

    /// Starred first, then alphabetical by name, then ID for deterministic ordering.
    static func sorted(_ list: [JazProject]) -> [JazProject] {
        list.sorted { lhs, rhs in
            if lhs.starred != rhs.starred {
                return lhs.starred && !rhs.starred
            }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

nonisolated struct ProjectListResult: Equatable, Sendable {
    var projects: [JazProject]
    var isLegacyFallback: Bool
}

nonisolated struct ProjectCreateRequest: Encodable, Sendable {
    var name: String
    var description: String?
    var starred: Bool?
    var archived: Bool?
    var paused: Bool?
    var coordinatorBotID: String?
    var defaultModel: String?
    var visibility: String?
    var memberUserIDs: [String]?
    var defaultEnvironmentID: String?
    var repos: [ProjectGitRepo]?
    var defaultGitRepos: [ProjectGitRepo]?
    var localFolders: [ProjectLocalFolder]?

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case starred
        case archived
        case paused
        case coordinatorBotID = "coordinator_bot_id"
        case defaultModel = "default_model"
        case visibility
        case memberUserIDs = "member_user_ids"
        case defaultEnvironmentID = "default_environment_id"
        case repos
        case defaultGitRepos = "default_git_repos"
        case localFolders = "local_folders"
    }
}

nonisolated struct ProjectPatchRequest: Encodable, Sendable {
    var name: String?
    var description: String?
    var starred: Bool?
    var archived: Bool?
    var paused: Bool?
    var coordinatorBotID: String?
    var defaultModel: String?
    var visibility: String?
    var memberUserIDs: [String]?
    var defaultEnvironmentID: String?
    var repos: [ProjectGitRepo]?
    var defaultGitRepos: [ProjectGitRepo]?
    var localFolders: [ProjectLocalFolder]?

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case starred
        case archived
        case paused
        case coordinatorBotID = "coordinator_bot_id"
        case defaultModel = "default_model"
        case visibility
        case memberUserIDs = "member_user_ids"
        case defaultEnvironmentID = "default_environment_id"
        case repos
        case defaultGitRepos = "default_git_repos"
        case localFolders = "local_folders"
    }
}

nonisolated struct ProjectFileEntry: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case dir
        case file
    }

    var path: String
    var name: String
    var kind: Kind
    var sizeBytes: Int64
    var contentType: String?
    var updatedAt: String?

    var id: String { path }

    var isDirectory: Bool { kind == .dir }

    enum CodingKeys: String, CodingKey {
        case path
        case name
        case kind
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
        case updatedAt = "updated_at"
    }

    init(
        path: String,
        name: String,
        kind: Kind,
        sizeBytes: Int64 = 0,
        contentType: String? = nil,
        updatedAt: String? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.contentType = contentType
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name)
        name = decodedName?.isEmpty == false ? decodedName! : (path.split(separator: "/").last.map(String.init) ?? path)
        let rawKind = try container.decodeIfPresent(String.self, forKey: .kind)?.lowercased()
        kind = rawKind == "dir" ? .dir : .file
        sizeBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    static func sorted(_ entries: [ProjectFileEntry]) -> [ProjectFileEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

nonisolated struct ProjectFilesResponse: Decodable, Sendable {
    var path: String?
    var entries: [ProjectFileEntry]?
}

nonisolated enum ProjectDocumentKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case instructions
    case memory

    var id: String { rawValue }

    var label: String {
        switch self {
        case .instructions:
            "Instructions"
        case .memory:
            "Memory"
        }
    }

    var description: String {
        switch self {
        case .instructions:
            "Every chat in this project follows these instructions."
        case .memory:
            "Every chat in this project keeps this in mind."
        }
    }

    var placeholder: String {
        switch self {
        case .instructions:
            "Add standing rules, tone, formatting requirements, or domain context for chats in this project…"
        case .memory:
            "Facts, decisions, and context chats in this project should remember…"
        }
    }

    var savedToast: String {
        switch self {
        case .instructions:
            "Saved project instructions"
        case .memory:
            "Saved project memory"
        }
    }
}

nonisolated struct ProjectDocument: Codable, Equatable, Hashable, Sendable {
    var bodyMD: String
    var version: String
    var updatedAt: String?
    var readOnly: Bool?

    static let empty = ProjectDocument(bodyMD: "", version: "", updatedAt: nil, readOnly: nil)

    enum CodingKeys: String, CodingKey {
        case bodyMD = "body_md"
        case content
        case version
        case updatedAt = "updated_at"
        case readOnly = "read_only"
    }

    init(bodyMD: String, version: String, updatedAt: String? = nil, readOnly: Bool? = nil) {
        self.bodyMD = bodyMD
        self.version = version
        self.updatedAt = updatedAt
        self.readOnly = readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let body = try container.decodeIfPresent(String.self, forKey: .bodyMD)
        let fallbackContent = try container.decodeIfPresent(String.self, forKey: .content)
        bodyMD = body ?? fallbackContent ?? ""
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bodyMD, forKey: .bodyMD)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(readOnly, forKey: .readOnly)
    }
}

nonisolated enum ProjectDocumentSaveOutcome: Equatable, Sendable {
    case saved(ProjectDocument)
    case conflict(current: ProjectDocument?)
}

nonisolated struct ThreadSpacePatchRequest: Encodable, Sendable {
    var spaceID: String

    enum CodingKeys: String, CodingKey {
        case spaceID = "space_id"
    }
}
