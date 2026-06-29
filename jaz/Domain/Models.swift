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

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
    }
}

extension QueuedMessage {
    var normalized: QueuedMessage? {
        let trimmedText = text.trimmed
        guard !trimmedText.isEmpty else { return nil }
        let normalizedAttachmentIDs = (attachmentIDs ?? [])
            .map(\.trimmed)
            .filter { !$0.isEmpty }
        return QueuedMessage(
            id: id,
            text: trimmedText,
            attachmentIDs: normalizedAttachmentIDs.isEmpty ? nil : normalizedAttachmentIDs,
            planRequested: planRequested == true ? true : nil
        )
    }

    static func normalized(_ messages: [QueuedMessage]?) -> [QueuedMessage] {
        (messages ?? []).compactMap(\.normalized)
    }
}

// Mirrors backend `queueRequest` in jaz/backend/.../internal/server/queue.go.
// Backend ops are `append | delete | edit | reorder | steer`. `delete`/`edit`/
// `steer` target a queued message by `id`; `reorder` sends the full ordered
// `ids` array.
struct QueueMutationRequest: Encodable, Sendable {
    var op: String
    var id: String?
    var ids: [String]?
    var message: QueuedMessage?

    private enum CodingKeys: String, CodingKey {
        case op, id, ids, message
    }

    // Manual encoder so we emit only the keys the backend expects for each op
    // (`null` fields would be alongside a `oneof`-style payload and could be
    // rejected, depending on backend's strictness).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(op, forKey: .op)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(ids, forKey: .ids)
        try c.encodeIfPresent(message, forKey: .message)
    }

    static func append(_ message: QueuedMessage) -> QueueMutationRequest {
        QueueMutationRequest(op: "append", message: message)
    }

    static func delete(id: String) -> QueueMutationRequest {
        QueueMutationRequest(op: "delete", id: id)
    }

    static func edit(id: String, text: String) -> QueueMutationRequest {
        QueueMutationRequest(op: "edit", id: id, message: QueuedMessage(text: text))
    }

    static func reorder(ids: [String]) -> QueueMutationRequest {
        QueueMutationRequest(op: "reorder", ids: ids)
    }

    static func steer(id: String) -> QueueMutationRequest {
        QueueMutationRequest(op: "steer", id: id)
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
    var updatedAt: String
    var lastAttentionAt: String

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
        case updatedAt = "updated_at"
        case lastAttentionAt = "last_attention_at"
    }

    var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        if !slug.hasPrefix("chat-") {
            return slug.replacingOccurrences(of: "-", with: " ")
        }
        if let date = ISODate.parse(createdAt) {
            if Calendar.current.isDateInToday(date) {
                return "Chat \(date.formatted(date: .omitted, time: .shortened))"
            }
            return "Chat \(date.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return slug.isEmpty ? id : slug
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

struct FeedResponse: Decodable, Sendable {
    var items: [FeedItem]?
}

struct FeedItem: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var lastMessage: FeedMessage

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case lastMessage = "last_message"
    }

    var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        let label = slug.replacingOccurrences(of: "-", with: " ")
        return label.isEmpty ? id : label
    }
}

struct FeedMessage: Decodable, Hashable, Sendable {
    var role: String
    var text: String?
    var tools: [FeedMessageTool]?
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case role
        case text
        case tools
        case createdAt = "created_at"
    }
}

struct FeedMessageTool: Decodable, Hashable, Sendable {
    var name: String?
    var detail: String?
}

struct ThreadSearchResult: Decodable, Identifiable, Hashable, Sendable {
    var threadID: String
    var threadSlug: String
    var threadTitle: String?
    var threadStatus: String?
    var threadRuntime: String?
    var threadAgent: String?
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
            lastAttentionAt: lastAttentionAt
        )
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case threadSlug = "thread_slug"
        case threadTitle = "thread_title"
        case threadStatus = "thread_status"
        case threadRuntime = "thread_runtime"
        case threadAgent = "thread_agent"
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

    struct Capabilities: Decodable, Sendable {
        var sessionFileRead: Bool?

        enum CodingKeys: String, CodingKey {
            case sessionFileRead = "session_file_read"
        }
    }
}

struct AuthCheckResponse: Decodable, Sendable {
    var ok: Bool
    var authKind: String?
    var deviceID: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case authKind = "auth_kind"
        case deviceID = "device_id"
    }
}

struct RepoInfo: Codable, Hashable, Sendable {
    var git: Bool
    var branch: String?
    var defaultBranch: String?
    var remoteURL: String?
    var webURL: String?
    var host: String?
    var owner: String?
    var repo: String?
    var hasUpstream: Bool?
    var noCommits: Bool?
    var needsPush: Bool?
    var dirty: Bool?
    var isWorktree: Bool?
    var mainBranch: String?
    var behind: Int?
    var worktreeMissing: Bool?
    var worktreeRestorable: Bool?
    var worktreeBranch: String?

    enum CodingKeys: String, CodingKey {
        case git
        case branch
        case defaultBranch = "default_branch"
        case remoteURL = "remote_url"
        case webURL = "web_url"
        case host
        case owner
        case repo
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

struct RepoChanges: Codable, Hashable, Sendable {
    var base: String?
    var files: [RepoFileChange]
    var totalAdded: Int
    var totalDeleted: Int

    enum CodingKeys: String, CodingKey {
        case base
        case files
        case totalAdded = "total_added"
        case totalDeleted = "total_deleted"
    }
}

struct RepoFilePatch: Codable, Hashable, Sendable {
    var path: String
    var patch: String
    var binary: Bool?
    var truncated: Bool?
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
    var description: String
    var path: String

    var id: String { path }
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

struct AddProjectRequest: Encodable, Sendable {
    var path: String
}

struct FilesystemDir: Decodable, Identifiable, Hashable, Sendable {
    var name: String
    var path: String
    var git: Bool

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case git
    }

    init(name: String, path: String, git: Bool = false) {
        self.name = name
        self.path = path
        self.git = git
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        path = try container.decode(String.self, forKey: .path)
        git = try container.decodeIfPresent(Bool.self, forKey: .git) ?? false
    }
}

struct FilesystemDirs: Decodable, Hashable, Sendable {
    var path: String
    var parent: String
    var git: Bool
    var dirs: [FilesystemDir]

    enum CodingKeys: String, CodingKey {
        case path
        case parent
        case git
        case dirs
    }

    init(path: String, parent: String = "", git: Bool = false, dirs: [FilesystemDir] = []) {
        self.path = path
        self.parent = parent
        self.git = git
        self.dirs = dirs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        parent = try container.decodeIfPresent(String.self, forKey: .parent) ?? ""
        git = try container.decodeIfPresent(Bool.self, forKey: .git) ?? false
        dirs = try container.decodeIfPresent([FilesystemDir].self, forKey: .dirs) ?? []
    }
}

struct AgentSettings: Codable, Sendable {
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

    enum CodingKeys: String, CodingKey {
        case enabled
        case command
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

struct ACPOptions: Codable, Hashable, Sendable {
    var reasoningEfforts: [ReasoningEffortOption]?

    enum CodingKeys: String, CodingKey {
        case reasoningEfforts = "reasoning_efforts"
    }
}

struct ReasoningEffortOption: Codable, Hashable, Sendable {
    var value: String
    var label: String
}

struct SessionMessagesPayload: Codable, Sendable {
    var session: JazSession
    var messages: [ChatMessage]?
    var activity: [ActivityEntry]?
    var events: [SessionEvent]?
    var acpMeta: [String: ACPMetaEntry]?
    var acpState: String?
    var acpAssistant: String?
    var acpThought: String?
    var acpModes: ACPModeState?
    var acpPlan: [PlanEntry]?
    var acpToolCalls: [ACPToolCall]?
    var acpPermissions: [ACPPermission]?
    var acpError: String?
    var acpChildren: [ACPJobSnapshot]?

    enum CodingKeys: String, CodingKey {
        case session
        case messages
        case activity
        case events
        case acpMeta = "acp_meta"
        case acpState = "acp_state"
        case acpAssistant = "acp_assistant"
        case acpThought = "acp_thought"
        case acpModes = "acp_modes"
        case acpPlan = "acp_plan"
        case acpToolCalls = "acp_tool_calls"
        case acpPermissions = "acp_permissions"
        case acpError = "acp_error"
        case acpChildren = "acp_children"
    }
}

struct ACPMetaEntry: Codable, Hashable, Sendable {
    var title: String?
    var slug: String?
}

struct ActivityEntry: Codable, Identifiable, Hashable, Sendable {
    var id: String?
    var kind: String
    var text: String?
    var status: String?
    var at: String
}

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    var seq: Int
    var role: String
    var content: String
    var reasoning: String?
    var blocks: [MessageBlock]
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case seq
        case role
        case content
        case reasoning
        case blocks
        case createdAt = "created_at"
    }

    var id: Int { seq }
}

struct MessageBlock: Codable, Identifiable, Hashable, Sendable {
    var type: String
    var text: String?
    var id: String?
    var name: String?
    var uri: String?
    var mimeType: String?
    var size: Int?
    var serverPath: String?
    var inputJSON: String?
    var result: String?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case id
        case name
        case uri
        case mimeType = "mime_type"
        case size
        case serverPath = "server_path"
        case inputJSON = "input_json"
        case result
    }

    var stableID: String {
        id ?? [type, name, text, uri].compactMap { $0 }.joined(separator: ":")
    }
}

struct AttachmentUpload: Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var mimeType: String?
    var size: Int
    var data: Data
}

struct Attachment: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var mimeType: String?
    var size: Int?
    var uri: String
    var serverPath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case mimeType = "mime_type"
        case size
        case uri
        case serverPath = "server_path"
    }
}

struct SessionEvent: Codable, Identifiable, Hashable, Sendable {
    var seq: Int?
    var sessionID: String
    var type: String
    var content: String?
    var acp: ACPEvent?
    var plan: PlanEvent?
    var permission: ACPPermission?
    var artifact: ArtifactEvent?
    var at: String

    enum CodingKeys: String, CodingKey {
        case seq
        case sessionID = "session_id"
        case type
        case content
        case acp
        case plan
        case permission
        case artifact
        case at
    }

    var id: String {
        if let seq { return "\(sessionID):\(seq)" }
        if let permission { return "\(type):\(permission.id)" }
        if let acp { return "\(type):\(acp.id):\(at)" }
        return "\(sessionID):\(type):\(at)"
    }
}

struct ACPEvent: Codable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var agent: String
    var sessionID: String
    var state: String
    var stopReason: String?
    var assistant: String?
    var thought: String?
    var error: String?
    var modes: ACPModeState?
    var plan: [PlanEntry]?
    var toolCalls: [ACPToolCall]?
    var permissions: [ACPPermission]?

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case agent
        case sessionID = "session_id"
        case state
        case stopReason = "stop_reason"
        case assistant
        case thought
        case error
        case modes
        case plan
        case toolCalls = "tool_calls"
        case permissions
    }
}

struct ACPModeState: Codable, Hashable, Sendable {
    var currentModeID: String?
    var executionModeID: String?
    var planModeID: String?
    var availableModes: [ACPMode]?

    enum CodingKeys: String, CodingKey {
        case currentModeID = "current_mode_id"
        case executionModeID = "execution_mode_id"
        case planModeID = "plan_mode_id"
        case availableModes = "available_modes"
    }
}

struct ACPMode: Codable, Hashable, Sendable {
    var id: String
    var name: String?
    var description: String?
}

struct PlanEvent: Codable, Hashable, Sendable {
    var explanation: String?
    var plan: [PlanEntry]?
    var awaitingApproval: Bool?

    enum CodingKeys: String, CodingKey {
        case explanation
        case plan
        case awaitingApproval = "awaiting_approval"
    }
}

struct PlanEntry: Codable, Identifiable, Hashable, Sendable {
    var content: String
    var status: String?
    var priority: String?

    var id: String { "\(content):\(status ?? ""):\(priority ?? "")" }
}

struct ACPToolCall: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String?
    var status: String?
}

struct ACPPermission: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var sessionID: String?
    var title: String?
    var content: String?
    var toolCallID: String?
    var options: [ACPPermissionOption]?
    var locations: [ACPPermissionLocation]?
    var questions: [ACPQuestion]?
    var status: String?
    var selectedOptionID: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sessionID = "session_id"
        case title
        case content
        case toolCallID = "tool_call_id"
        case options
        case locations
        case questions
        case status
        case selectedOptionID = "selected_option_id"
    }
}

struct ACPPermissionOption: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: String?
}

struct ACPPermissionLocation: Codable, Hashable, Sendable {
    var path: String
    var line: Int?
}

struct ACPQuestion: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var header: String?
    var question: String
    var isOther: Bool?
    var isSecret: Bool?
    var options: [ACPQuestionOption]?

    enum CodingKeys: String, CodingKey {
        case id
        case header
        case question
        case isOther = "is_other"
        case isSecret = "is_secret"
        case options
    }
}

struct ACPQuestionOption: Codable, Hashable, Sendable {
    var label: String
    var description: String?
}

struct ArtifactEvent: Codable, Hashable, Sendable {
    var title: String
    var widgetCode: String
    var loadingMessages: [String]?
    var artifactType: String?
    var bytes: Int?

    enum CodingKeys: String, CodingKey {
        case title
        case widgetCode = "widget_code"
        case loadingMessages = "loading_messages"
        case artifactType = "artifact_type"
        case bytes
    }
}

struct ACPJobSnapshot: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var acpAgent: String
    var acpSession: String
    var state: String
    var stopReason: String?
    var assistant: String?
    var thought: String?
    var error: String?
    var modes: ACPModeState?
    var plan: [PlanEntry]?
    var toolCalls: [ACPToolCall]?
    var permissions: [ACPPermission]?
    var parentVisible: Bool?
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case acpAgent = "acp_agent"
        case acpSession = "acp_session"
        case state
        case stopReason = "stop_reason"
        case assistant
        case thought
        case error
        case modes
        case plan
        case toolCalls = "tool_calls"
        case permissions
        case parentVisible = "parent_visible"
        case updatedAt = "updated_at"
    }
}

struct CreateSessionRequest: Encodable, Sendable {
    var title: String?
    var runtime: String?
    var agent: String?
    var directory: String?
    var worktree: Bool?
    var modelProvider: String?
    var model: String?
    var reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case title
        case runtime
        case agent
        case directory
        case worktree
        case modelProvider = "model_provider"
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

struct SendMessageRequest: Encodable, Sendable {
    var message: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var voice: Bool?

    enum CodingKeys: String, CodingKey {
        case message
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
        case voice
    }
}

struct AudioTranscriptionResponse: Decodable, Sendable {
    var text: String
}

struct SpeakRequest: Encodable, Sendable {
    var text: String
}

struct AgentStreamEvent: Decodable, Sendable {
    var type: String
    var delta: String?
    var reasoning: String?
    var toolCall: ToolCallJSON?
    var toolName: String?
    var result: String?
    var error: String?
    var at: String?

    enum CodingKeys: String, CodingKey {
        case type
        case delta
        case reasoning
        case toolCall = "tool_call"
        case toolName = "tool_name"
        case result
        case error
        case at
    }
}

struct ToolCallJSON: Decodable, Hashable, Sendable {
    var id: String
    var type: String
    var function: ToolCallFunction
}

struct ToolCallFunction: Decodable, Hashable, Sendable {
    var name: String
    var arguments: String
}

struct InteractiveResponseRequest: Encodable, Sendable {
    var requestID: String?
    var optionID: String?
    var text: String?
    var planRequested: Bool?
    var parentVisible: Bool?
    var answers: [String: InteractiveAnswerValue]?

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case optionID = "option_id"
        case text
        case planRequested = "plan_requested"
        case parentVisible = "parent_visible"
        case answers
    }
}

struct InteractiveAnswerValue: Encodable, Sendable {
    var answers: [String]
}

struct OKResponse: Decodable, Sendable {
    var ok: Bool
}

nonisolated enum ISODate {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return fractional.date(from: value) ?? plain.date(from: value)
    }

    static func format(_ date: Date) -> String {
        plain.string(from: date)
    }
}
