import Foundation

struct RuntimeRef: Codable, Hashable, Sendable {
    var type: String
    var agent: String?
    var sessionID: String?
    var cwd: String?
    var projectPath: String?

    enum CodingKeys: String, CodingKey {
        case type
        case agent
        case sessionID = "session_id"
        case cwd
        case projectPath = "project_path"
    }

    nonisolated init(
        type: String = "acp",
        agent: String? = nil,
        sessionID: String? = nil,
        cwd: String? = nil,
        projectPath: String? = nil
    ) {
        self.type = type
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectPath = projectPath
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "acp"
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
    }

    /// Decodes a `RuntimeRef` from either a JSON object (`jaz-cloud` `json.RawMessage`)
    /// or a legacy JSON-encoded string, returning `nil` when absent or null.
    nonisolated static func decodePolymorphic<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> RuntimeRef? {
        if let object = (try? container.decodeIfPresent(RuntimeRef.self, forKey: key)) ?? nil {
            return object
        }
        guard let raw = ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil)?.trimmed.nilIfEmpty,
              let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(RuntimeRef.self, from: data)
    }
}

struct Usage: Codable, Hashable, Sendable {
    var inputTokens: Int?
    var cachedInputTokens: Int?
    var cachedWriteTokens: Int?
    var outputTokens: Int?
    var reasoningOutputTokens: Int?
    var totalTokens: Int?
    var contextTokens: Int?
    var contextWindowTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case cachedWriteTokens = "cached_write_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
        case totalTokens = "total_tokens"
        case contextTokens = "context_tokens"
        case contextWindowTokens = "context_window_tokens"
    }
}

struct QueuedMessage: Codable, Hashable, Sendable {
    var id: String?
    var text: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var action: String?
    var contexts: [JSONValue]?
    var quotes: [String]?
    var goalRequested: Bool?
    var clientRequestID: String? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
        case action, contexts, quotes
        case goalRequested = "goal_requested"
        case clientRequestID = "client_request_id"
    }
}

extension QueuedMessage {
    var normalized: QueuedMessage? {
        var message = self
        message.text = text.trimmed
        message.id = id?.trimmed
        let attachments = (attachmentIDs ?? [])
            .map(\.trimmed)
            .filter { !$0.isEmpty }
        message.attachmentIDs = attachments.isEmpty ? nil : attachments
        guard !message.text.isEmpty || !attachments.isEmpty ||
                contexts?.isEmpty == false || quotes?.contains(where: { !$0.trimmed.isEmpty }) == true ||
                action?.isEmpty == false
        else {
            return nil
        }
        return message
    }

    static func normalized(_ messages: [QueuedMessage]?) -> [QueuedMessage] {
        (messages ?? []).compactMap(\.normalized)
    }
}

// Mirrors backend `queueRequest` in jaz/backend/.../internal/server/queue.go.
// Backend ops are `append | delete | edit | reorder | steer`. `delete`/`edit`/
// `steer` target a queued message by `id`; `reorder` sends the full ordered
// `ids` array.
enum QueueMutationRequest: Encodable, Sendable {
    case append(QueuedMessage)
    case delete(id: String)
    case edit(id: String, text: String)
    case reorder(ids: [String])
    case steer(id: String)

    var requiresQueueControls: Bool {
        if case .append = self { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case op, id, ids, message
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .append(message):
            try container.encode("append", forKey: .op)
            try container.encode(message, forKey: .message)
        case let .delete(id):
            try container.encode("delete", forKey: .op)
            try container.encode(id, forKey: .id)
        case let .edit(id, text):
            try container.encode("edit", forKey: .op)
            try container.encode(id, forKey: .id)
            try container.encode(QueuedMessage(text: text), forKey: .message)
        case let .reorder(ids):
            try container.encode("reorder", forKey: .op)
            try container.encode(ids, forKey: .ids)
        case let .steer(id):
            try container.encode("steer", forKey: .op)
            try container.encode(id, forKey: .id)
        }
    }

    /// Whether the server's `queue` shows this change made to `previous`, so
    /// the server saved it even when its response never arrived.
    func isApplied(to previous: [QueuedMessage], in queue: [QueuedMessage]) -> Bool {
        switch self {
        case let .append(message):
            if let requestID = message.clientRequestID {
                return queue.contains { $0.clientRequestID == requestID }
            }
            let previousIDs = Set(previous.compactMap(\.id))
            return queue.contains { entry in
                guard let id = entry.id, !previousIDs.contains(id) else {
                    return false
                }
                return entry.text == message.text &&
                    entry.attachmentIDs == message.attachmentIDs &&
                    entry.contexts == message.contexts &&
                    (entry.planRequested ?? false) == (message.planRequested ?? false)
            }
        case let .delete(id), let .steer(id):
            return !queue.contains { $0.id == id }
        case let .edit(id, text):
            return queue.first { $0.id == id }?.text == text
        case let .reorder(ids):
            return queue.compactMap(\.id) == ids
        }
    }
}

struct JazSession: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var status: String
    var error: String?
    var archived: Bool?
    var pinned: Bool?
    var unread: Bool?
    var runtime: String
    var runtimeRef: RuntimeRef?
    var modelProvider: String?
    var model: String?
    var reasoningEffort: String?
    var usage: Usage?
    var queuedMessages: [QueuedMessage]?
    var createdAt: String
    var completedAt: String?
    var updatedAt: String
    var lastAttentionAt: String
    /// What created the thread, such as a bot; empty for interactive chat.
    var sourceType: String? = nil
    /// Cloud space membership, when the thread belongs to a Cloud space.
    var spaceID: String? = nil
    /// Cloud thread visibility (`private` or `space`), absent on local servers.
    var visibility: String? = nil
    /// Cloud sandbox run identifier, when present on projected Cloud threads.
    var runID: String? = nil
    var openingTurnID: String? = nil
    /// A prompt sent into the running turn that its agent has not taken yet.
    var pendingSteerMessage: QueuedMessage? = nil
    /// The goal the thread's agent keeps working towards, as last recorded.
    var goal: ThreadGoal? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case status
        case error
        case archived
        case pinned
        case unread
        case runtime
        case runtimeRef = "runtime_ref"
        case modelProvider = "model_provider"
        case model
        case reasoningEffort = "reasoning_effort"
        case usage
        case queuedMessages = "queued_messages"
        case createdAt = "created_at"
        case completedAt = "completed_at"
        case updatedAt = "updated_at"
        case lastAttentionAt = "last_attention_at"
        case sourceType = "source_type"
        case spaceID = "space_id"
        case visibility
        case runID = "run_id"
        case openingTurnID = "opening_turn_id"
        case pendingSteerMessage = "pending_steer_message"
        case goal
    }

    /// The thread list omits sourced threads such as bots, as the backend's
    /// default session listing does.
    var isSourced: Bool {
        !(sourceType ?? "").isEmpty
    }

    var displayTitle: String {
        SessionTitleFormatter.displayTitle(
            title: title,
            slug: slug,
            id: id,
            fallbackDates: [createdAt, updatedAt]
        )
    }

    var attentionDate: Date? {
        ISODate.parse(lastAttentionAt) ?? ISODate.parse(updatedAt) ?? ISODate.parse(createdAt)
    }

    /// Whether this session runs on the ACP runtime. A session counts as ACP
    /// when either `runtime` or the richer `runtimeRef.type` says so — the two
    /// can disagree, so every feature gate must consult this single source of
    /// truth rather than re-deriving the check inline.
    var isACP: Bool {
        runtime.lowercased() == "acp" || runtimeRef?.type.lowercased() == "acp"
    }
}

nonisolated enum SessionTitleFormatter {
    static func displayTitle(
        title: String?,
        slug: String,
        id: String,
        fallbackDates: [String]
    ) -> String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAutoSlug = trimmedSlug.isEmpty
            || trimmedSlug == id
            || trimmedSlug.hasPrefix("chat-")
            || UUID(uuidString: trimmedSlug) != nil
        if !isAutoSlug {
            return trimmedSlug.replacingOccurrences(of: "-", with: " ")
        }
        if let date = fallbackDates.compactMap({ ISODate.time($0) }).first {
            if Calendar.current.isDateInToday(date) {
                return "Chat \(date.formatted(date: .omitted, time: .shortened))"
            }
            return "Chat \(date.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return "New chat"
    }
}

extension JazSession {
    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        slug = try values.decode(String.self, forKey: .slug)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        parentID = try values.decodeIfPresent(String.self, forKey: .parentID)
        status = try values.decode(String.self, forKey: .status)
        error = try values.decodeIfPresent(String.self, forKey: .error)
        archived = try values.decodeIfPresent(Bool.self, forKey: .archived)
        pinned = try values.decodeIfPresent(Bool.self, forKey: .pinned)
        unread = try values.decodeIfPresent(Bool.self, forKey: .unread)
        runtime = try values.decode(String.self, forKey: .runtime)
        runtimeRef = try values.decodeIfPresent(RuntimeRef.self, forKey: .runtimeRef)
        modelProvider = try values.decodeIfPresent(String.self, forKey: .modelProvider)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try values.decodeIfPresent(String.self, forKey: .reasoningEffort)
        usage = try values.decodeIfPresent(Usage.self, forKey: .usage)
        queuedMessages = try values.decodeIfPresent([QueuedMessage].self, forKey: .queuedMessages)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        completedAt = try values.decodeIfPresent(String.self, forKey: .completedAt)
        updatedAt = try values.decode(String.self, forKey: .updatedAt)
        lastAttentionAt = try values.decodeIfPresent(String.self, forKey: .lastAttentionAt) ?? updatedAt
        sourceType = try values.decodeIfPresent(String.self, forKey: .sourceType)
        spaceID = try values.decodeIfPresent(String.self, forKey: .spaceID)
        visibility = try values.decodeIfPresent(String.self, forKey: .visibility)
        runID = try values.decodeIfPresent(String.self, forKey: .runID)
        openingTurnID = try values.decodeIfPresent(String.self, forKey: .openingTurnID)
        pendingSteerMessage = try values.decodeIfPresent(QueuedMessage.self, forKey: .pendingSteerMessage)
        goal = try values.decodeIfPresent(ThreadGoal.self, forKey: .goal)
    }
}

struct ParsedTimestamp: Hashable, Sendable {
    var raw: String
    var date: Date

    init?(raw: String?) {
        guard let raw, let date = ISODate.parse(raw) else { return nil }
        self.raw = raw
        self.date = date
    }

    init(raw: String, date: Date) {
        self.raw = raw
        self.date = date
    }

    static func latest(_ lhs: ParsedTimestamp?, _ rhs: ParsedTimestamp?) -> ParsedTimestamp? {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)):
            return left.date >= right.date ? left : right
        case let (.some(left), .none):
            return left
        case let (.none, .some(right)):
            return right
        case (.none, .none):
            return nil
        }
    }
}

struct SessionsResponse: Decodable, Sendable {
    var sessions: [JazSession]?
}

struct ThreadSearchResponse: Decodable, Sendable {
    var results: [ThreadSearchResult]?
}

struct ThreadSearchResult: Decodable, Identifiable, Hashable, Sendable {
    var threadID: String
    var threadSlug: String
    var threadTitle: String?
    var threadStatus: String?
    var threadRuntime: String?
    var threadAgent: String?
    var spaceID: String?
    var parentID: String?
    var archived: Bool?
    var messageSeq: Int64?
    var snippet: String?
    var hitCount: Int?
    var updatedAt: String
    var lastAttentionAt: String

    var id: String { threadID }

    /// Adapt a search hit into a `JazSession` so results can render with the
    /// exact same `ThreadRow` as the threads list. Fields the search endpoint
    /// doesn't return fall back to neutral defaults; when the thread is already
    /// loaded the caller prefers the real session over this synthesized one.
    var asSession: JazSession {
        JazSession(
            id: threadID,
            slug: threadSlug,
            title: threadTitle,
            parentID: parentID,
            status: threadStatus ?? "idle",
            error: nil,
            archived: archived,
            pinned: nil,
            runtime: threadRuntime ?? "acp",
            runtimeRef: nil,
            modelProvider: nil,
            model: nil,
            reasoningEffort: nil,
            usage: nil,
            queuedMessages: nil,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            lastAttentionAt: lastAttentionAt,
            spaceID: spaceID
        )
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case threadSlug = "thread_slug"
        case threadTitle = "thread_title"
        case threadStatus = "thread_status"
        case threadRuntime = "thread_runtime"
        case threadAgent = "thread_agent"
        case spaceID = "space_id"
        case parentID = "parent_id"
        case archived
        case messageSeq = "message_seq"
        case snippet
        case hitCount = "hit_count"
        case updatedAt = "updated_at"
        case lastAttentionAt = "last_attention_at"
    }
}

struct HealthResponse: Decodable, Sendable {
    var ok: Bool
    var authRequired: Bool?
    var capabilities: Capabilities?

    enum CodingKeys: String, CodingKey {
        case ok
        case authRequired = "auth_required"
        case capabilities
    }

    struct Capabilities: Codable, Hashable, Sendable {
        var sessionFileRead: Bool?
        var authRefresh: Bool?
        var spaces: Bool?
        var boards: Bool?
        var apps: Bool?
        var mcpApps: Bool?
        var bots: Bool?
        var loops: Bool?
        var widgets: Bool?
        var threadControls: Bool?
        var threadPluginViews: Bool?
        var swarm: Bool?
        var threadSearch: Bool?
        var pagination: Bool?
        var sseResume: Bool?
        var createWithInitialMessage: Bool?
        var queueMutations: Bool?
        var planMode: Bool?
        var unifiedLocalExecution: Bool?
        var gitDiff: Bool?
        var github: Bool?
        var push: Bool?
        var voice: Bool?
        var serverBotContext: Bool?
        var environments: Bool?
        var cloudEnvironments: Bool?
        var connectedMachines: Bool?
        var memory: Bool?
        var feed: Bool?
        var messageReplies: Bool?
        var messageReactions: Bool?

        enum CodingKeys: String, CodingKey {
            case sessionFileRead = "session_file_read"
            case authRefresh = "auth_refresh"
            case spaces
            case boards
            case apps
            case mcpApps = "mcp_apps"
            case bots
            case loops
            case widgets
            case threadControls = "thread_controls"
            case threadPluginViews = "thread_plugin_views"
            case swarm
            case threadSearch = "thread_search"
            case pagination, push, voice, environments, memory, feed, github
            case cloudEnvironments = "cloud_environments"
            case connectedMachines = "connected_machines"
            case serverBotContext = "server_bot_context"
            case sseResume = "sse_resume"
            case createWithInitialMessage = "create_with_initial_message"
            case queueMutations = "queue_mutations"
            case planMode = "plan_mode"
            case unifiedLocalExecution = "unified_local_execution"
            case gitDiff = "git_diff"
            case messageReplies = "message_replies"
            case messageReactions = "message_reactions"
        }
    }
}

struct AuthCheckResponse: Decodable, Sendable {
    var ok: Bool
    var authKind: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case authKind = "auth_kind"
    }
}

struct RepoInfo: Codable, Hashable, Sendable {
    var git: Bool
    var branch: String? = nil
    var defaultBranch: String? = nil
    var baseBranch: String? = nil
    var remoteURL: String? = nil
    var webURL: String? = nil
    var host: String? = nil
    var owner: String? = nil
    var repo: String? = nil
    var mountDir: String? = nil
    var hasUpstream: Bool? = nil
    var noCommits: Bool? = nil
    var needsPush: Bool? = nil
    var dirty: Bool? = nil
    var isWorktree: Bool? = nil
    var mainBranch: String? = nil
    var ahead: Int? = nil
    var behind: Int? = nil
    var worktreeMissing: Bool? = nil
    var worktreeRestorable: Bool? = nil
    var worktreeBranch: String? = nil
    var head: String? = nil
    var attached: Bool? = nil
    var prNumber: Int? = nil
    var prURL: String? = nil
    var prState: String? = nil
    var checksStatus: String? = nil
    var repos: [RepoAttachment]? = nil

    enum CodingKeys: String, CodingKey {
        case git, head, attached, repos, ahead
        case branch
        case defaultBranch = "default_branch"
        case baseBranch = "base_branch"
        case remoteURL = "remote_url"
        case webURL = "web_url"
        case host
        case owner
        case repo
        case mountDir = "mount_dir"
        case hasUpstream = "has_upstream"
        case noCommits = "no_commits"
        case needsPush = "needs_push"
        case dirty
        case isWorktree = "is_worktree"
        case mainBranch = "main_branch"
        case behind
        case worktreeMissing = "worktree_missing"
        case worktreeRestorable = "worktree_restorable"
        case worktreeBranch = "worktree_branch"
        case prNumber = "pr_number"
        case prURL = "pr_url"
        case prState = "pr_state"
        case checksStatus = "checks_status"
    }
}

struct RepoCommitRequest: Encodable, Sendable {
    var message: String?
}

struct RepoMergeResult: Codable, Hashable, Sendable {
    var cwd: String
    // The backend may omit `moved`; treat an absent value as "not moved" so a
    // hand-off never fails to decode. (Non-optional Bool would throw on a
    // missing key, which silently broke the merge/hand-off action.)
    var moved: Bool?
    var info: RepoInfo
}

struct RepoFileChange: Codable, Identifiable, Hashable, Sendable {
    var path: String
    var oldPath: String?
    var status: String
    var added: Int
    var deleted: Int
    var binary: Bool?

    enum CodingKeys: String, CodingKey {
        case path
        case oldPath = "old_path"
        case status
        case added
        case deleted
        case binary
    }

    var id: String {
        "\(status):\(path)"
    }
}

struct RepoAttachment: Codable, Hashable, Sendable {
    var repo: String
    var baseBranch: String?
    var branch: String?
    var mountDir: String?
    var dirty: Bool? = nil
    var ahead: Int? = nil
    var behind: Int? = nil
    var prNumber: Int? = nil
    var prURL: String? = nil
    var prState: String? = nil
    var checksStatus: String? = nil

    enum CodingKeys: String, CodingKey {
        case repo, branch, dirty, ahead, behind
        case baseBranch = "base_branch"
        case mountDir = "mount_dir"
        case prNumber = "pr_number"
        case prURL = "pr_url"
        case prState = "pr_state"
        case checksStatus = "checks_status"
    }

    var selector: String { mountDir?.nilIfEmpty ?? repo }
}

struct RepoChanges: Codable, Hashable, Sendable {
    var base: String?
    var files: [RepoFileChange] = []
    var totalAdded: Int = 0
    var totalDeleted: Int = 0
    var baseKind: String? = nil

    enum CodingKeys: String, CodingKey {
        case base
        case files
        case totalAdded = "total_added"
        case totalDeleted = "total_deleted"
        case baseKind = "base_kind"
    }
}

extension RepoChanges {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        base = try container.decodeIfPresent(String.self, forKey: .base)
        files = try container.decodeIfPresent([RepoFileChange].self, forKey: .files) ?? []
        totalAdded = try container.decodeIfPresent(Int.self, forKey: .totalAdded) ?? 0
        totalDeleted = try container.decodeIfPresent(Int.self, forKey: .totalDeleted) ?? 0
        baseKind = try container.decodeIfPresent(String.self, forKey: .baseKind)
    }
}

struct RepoFilePatch: Codable, Hashable, Sendable {
    var path: String
    var patch: String
    var binary: Bool?
    var truncated: Bool?
    var available: Bool? = nil
}

extension RepoFilePatch {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        patch = try container.decodeIfPresent(String.self, forKey: .patch) ?? ""
        binary = try container.decodeIfPresent(Bool.self, forKey: .binary)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated)
        available = try container.decodeIfPresent(Bool.self, forKey: .available)
    }
}

struct SessionFileRead: Codable, Hashable, Sendable {
    var path: String
    var relativePath: String?
    var content: String?
    var size: Int
    var binary: Bool?
    var truncated: Bool?

    enum CodingKeys: String, CodingKey {
        case path
        case relativePath = "relative_path"
        case content
        case size
        case binary
        case truncated
    }
}

struct WorkspaceFileEntry: Codable, Identifiable, Hashable, Sendable {
    var path: String
    var dir: Bool

    var id: String { path }
}

struct WorkspaceFileIndex: Codable, Hashable, Sendable {
    var root: String
    var entries: [WorkspaceFileEntry]
    var truncated: Bool
}

struct SkillInfo: Codable, Identifiable, Hashable, Sendable {
    var name: String
    var description: String = ""
    var path: String = ""

    var id: String { path.isEmpty ? name : path }
}

extension SkillInfo {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
    }
}

struct SkillsResponse: Decodable, Sendable {
    var skills: [SkillInfo]?
}

struct Project: Codable, Identifiable, Hashable, Sendable {
    var name: String
    var path: String
    var git: Bool

    var id: String { path }
}

struct ProjectsResponse: Decodable, Sendable {
    var projects: [Project]?
}

struct AgentSettings: Codable, Hashable, Sendable {
    var native: NativeSettings?
    var providers: [NativeProviderOption]?
    var acp: [String: ACPAgentSettings]
    var agents: [String]
    var acpOptions: [String: ACPOptions]?

    enum CodingKeys: String, CodingKey {
        case native
        case providers
        case acp
        case agents
        case acpOptions = "acp_options"
    }

    init(
        native: NativeSettings? = nil,
        providers: [NativeProviderOption]? = nil,
        acp: [String: ACPAgentSettings] = [:],
        agents: [String] = [],
        acpOptions: [String: ACPOptions]? = nil
    ) {
        self.native = native
        self.providers = providers
        self.acp = acp
        self.agents = agents
        self.acpOptions = acpOptions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        native = try container.decodeIfPresent(NativeSettings.self, forKey: .native)
        providers = try container.decodeIfPresent([NativeProviderOption].self, forKey: .providers)
        acp = try container.decodeIfPresent([String: ACPAgentSettings].self, forKey: .acp) ?? [:]
        agents = try container.decodeIfPresent([String].self, forKey: .agents) ?? []
        acpOptions = try container.decodeIfPresent([String: ACPOptions].self, forKey: .acpOptions)
    }

    var enabledAgents: [String] {
        // Prefer the explicit `agents` ordering when present; otherwise fall back to the
        // keys in `acp` so we can still surface agents on backends that don't ship the
        // legacy `agents` array.
        let ordered = agents.isEmpty ? Array(acp.keys).sorted() : agents
        return ordered.filter { acp[$0]?.enabled != false }
    }

    var implementedProviders: [NativeProviderOption] {
        (providers ?? []).filter(\.implemented)
    }
}

struct NativeSettings: Codable, Hashable, Sendable {
    var modelProvider: String?
    var model: String
    var reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case modelProvider = "model_provider"
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

struct NativeProviderOption: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var baseURL: String
    var apiKeyEnv: String?
    var defaultModel: String?
    var defaultReasoningEffort: String?
    var implemented: Bool
    var configured: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case baseURL = "base_url"
        case apiKeyEnv = "api_key_env"
        case defaultModel = "default_model"
        case defaultReasoningEffort = "default_reasoning_effort"
        case implemented
        case configured
    }
}

struct ACPAgentSettings: Codable, Hashable, Sendable {
    var enabled: Bool
    var command: String?
    var model: String?
    var reasoningEffort: String?
    /// Optional human-readable label for a Cloud model profile (e.g. "OpenAI", "Vertex AI").
    var displayName: String? = nil
    /// Canonical agent logo key for a Cloud model profile (e.g. "codex", "claude", "antigravity", "grok").
    var logoAgent: String? = nil

    enum CodingKeys: String, CodingKey {
        case enabled
        case command
        case model
        case reasoningEffort = "reasoning_effort"
        case displayName = "display_name"
        case logoAgent = "logo_agent"
    }
}

struct ACPOptions: Codable, Hashable, Sendable {
    var reasoningEfforts: [ReasoningEffortOption]?
    var models: [ModelCatalogEntry]?

    enum CodingKeys: String, CodingKey {
        case reasoningEfforts = "reasoning_efforts"
        case models
    }
}

struct ReasoningEffortOption: Codable, Hashable, Sendable {
    var value: String
    var label: String
}
