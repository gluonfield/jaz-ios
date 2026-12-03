import Foundation

/// Canonical Project Overview models mirroring `jaz-cloud/internal/storage/project_overview.go`
/// (`GET /v1/spaces/{id}/overview` and SSE `GET /v1/spaces/{id}/overview/events`), shared identically
/// across Local Jaz and Jaz Cloud.

nonisolated struct ProjectStatusCanvas: Codable, Equatable, Hashable, Sendable {
    var title: String
    var summary: String
    var html: String
    var revision: Int64
    var updatedBy: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case title
        case summary
        case html
        case revision
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }

    init(
        title: String = "",
        summary: String = "",
        html: String = "",
        revision: Int64 = 0,
        updatedBy: String? = nil,
        updatedAt: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.html = html
        self.revision = revision
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        html = try container.decodeIfPresent(String.self, forKey: .html) ?? ""
        revision = try container.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        updatedBy = try container.decodeIfPresent(String.self, forKey: .updatedBy)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var hasRenderableHTML: Bool {
        !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

nonisolated struct ProjectToolActivity: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var tool: String
    var title: String?
    var kind: String?
    var status: String
    var startedAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case tool
        case title
        case kind
        case status
        case startedAt = "started_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        tool: String,
        title: String? = nil,
        kind: String? = nil,
        status: String = "in_progress",
        startedAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.tool = tool
        self.title = title
        self.kind = kind
        self.status = status
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        tool = try container.decodeIfPresent(String.self, forKey: .tool) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "in_progress"
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var displayLabel: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return tool.isEmpty ? "Tool" : tool
    }
}

nonisolated struct ProjectSubagentActivity: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var title: String?
    var status: String
    var startedAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case status
        case startedAt = "started_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        title: String? = nil,
        status: String = "in_progress",
        startedAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "in_progress"
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

nonisolated struct ProjectTodoItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    var content: String
    var status: String

    var id: String { "\(status):\(content)" }

    init(content: String, status: String = "pending") {
        self.content = content
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "pending"
    }
}

nonisolated struct ProjectTodoProgress: Codable, Equatable, Hashable, Sendable {
    var completed: Int
    var inProgress: Int
    var pending: Int
    var total: Int
    var explanation: String?
    var items: [ProjectTodoItem]

    static let empty = ProjectTodoProgress()

    enum CodingKeys: String, CodingKey {
        case completed
        case inProgress = "in_progress"
        case pending
        case total
        case explanation
        case items
    }

    init(
        completed: Int = 0,
        inProgress: Int = 0,
        pending: Int = 0,
        total: Int = 0,
        explanation: String? = nil,
        items: [ProjectTodoItem] = []
    ) {
        self.completed = completed
        self.inProgress = inProgress
        self.pending = pending
        self.total = total
        self.explanation = explanation
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        completed = try container.decodeIfPresent(Int.self, forKey: .completed) ?? 0
        inProgress = try container.decodeIfPresent(Int.self, forKey: .inProgress) ?? 0
        pending = try container.decodeIfPresent(Int.self, forKey: .pending) ?? 0
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? 0
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation)
        items = try container.decodeIfPresent([ProjectTodoItem].self, forKey: .items) ?? []
    }

    var hasProgress: Bool {
        total > 0 || !items.isEmpty
    }

    var activeItem: ProjectTodoItem? {
        items.first { $0.status == "in_progress" } ?? items.first { $0.status == "pending" }
    }
}

nonisolated struct ProjectWorkerProgress: Codable, Equatable, Hashable, Sendable {
    var status: String
    var thinking: Bool
    var turnEpoch: Int64?
    var executor: String?
    var activeTool: ProjectToolActivity?
    var recentTools: [ProjectToolActivity]
    var activeSubagents: [ProjectSubagentActivity]

    enum CodingKeys: String, CodingKey {
        case status
        case thinking
        case turnEpoch = "turn_epoch"
        case executor
        case activeTool = "active_tool"
        case recentTools = "recent_tools"
        case activeSubagents = "active_subagents"
    }

    init(
        status: String = "idle",
        thinking: Bool = false,
        turnEpoch: Int64? = nil,
        executor: String? = nil,
        activeTool: ProjectToolActivity? = nil,
        recentTools: [ProjectToolActivity] = [],
        activeSubagents: [ProjectSubagentActivity] = []
    ) {
        self.status = status
        self.thinking = thinking
        self.turnEpoch = turnEpoch
        self.executor = executor
        self.activeTool = activeTool
        self.recentTools = recentTools
        self.activeSubagents = activeSubagents
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        thinking = try container.decodeIfPresent(Bool.self, forKey: .thinking) ?? false
        turnEpoch = try container.decodeIfPresent(Int64.self, forKey: .turnEpoch)
        executor = try container.decodeIfPresent(String.self, forKey: .executor)
        activeTool = try container.decodeIfPresent(ProjectToolActivity.self, forKey: .activeTool)
        recentTools = try container.decodeIfPresent([ProjectToolActivity].self, forKey: .recentTools) ?? []
        activeSubagents = try container.decodeIfPresent([ProjectSubagentActivity].self, forKey: .activeSubagents) ?? []
    }

    var isWorking: Bool {
        status == "running" || status == "queued"
    }

    var summaryLine: String? {
        if let activeTool {
            return "Running \(activeTool.displayLabel)"
        }
        if !activeSubagents.isEmpty {
            let count = activeSubagents.count
            return count == 1
                ? "Subagent: \(activeSubagents[0].title ?? "Working")"
                : "\(count) subagents running"
        }
        if thinking {
            return "Thinking…"
        }
        if status == "queued" {
            return "Queued"
        }
        if status == "running" {
            return "Working…"
        }
        if status == "failed" {
            return "Failed"
        }
        return nil
    }
}

nonisolated struct ProjectChildTally: Codable, Equatable, Hashable, Sendable {
    var done: Int
    var working: Int
    var total: Int

    init(done: Int = 0, working: Int = 0, total: Int = 0) {
        self.done = done
        self.working = working
        self.total = total
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        done = try container.decodeIfPresent(Int.self, forKey: .done) ?? 0
        working = try container.decodeIfPresent(Int.self, forKey: .working) ?? 0
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? 0
    }
}

nonisolated enum ProjectOverviewState: String, Codable, Hashable, Sendable {
    case working
    case needsAttention = "needs_attention"
    case readyForReview = "ready_for_review"
    case idle
    case resolved

    init(raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "working":
            self = .working
        case "needs_attention":
            self = .needsAttention
        case "ready_for_review":
            self = .readyForReview
        case "resolved":
            self = .resolved
        default:
            self = .idle
        }
    }

    var label: String {
        switch self {
        case .working:
            "Working"
        case .needsAttention:
            "Needs attention"
        case .readyForReview:
            "Ready for review"
        case .idle:
            "Idle"
        case .resolved:
            "Resolved"
        }
    }
}

nonisolated struct ProjectOverviewThread: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var status: String
    var overviewState: String
    var parentThreadID: String?
    var sourceType: String?
    var sourceID: String?
    var ownerUserID: String?
    var ownerDisplayName: String?
    var agent: String?
    var model: String?
    var reasoningEffort: String?
    var gitRepo: String?
    var gitBranch: String?
    var gitPRNumber: Int?
    var gitPRURL: String?
    var unread: Bool
    var pinned: Bool
    var archived: Bool
    var latestEventSeq: Int64
    var createdAt: String?
    var updatedAt: String?
    var lastAttentionAt: String?
    var completedAt: String?
    var worker: ProjectWorkerProgress?
    var todo: ProjectTodoProgress
    var childTally: ProjectChildTally?
    var children: [ProjectOverviewThread]

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case status
        case overviewState = "overview_state"
        case parentThreadID = "parent_thread_id"
        case sourceType = "source_type"
        case sourceID = "source_id"
        case ownerUserID = "owner_user_id"
        case ownerDisplayName = "owner_display_name"
        case agent
        case model
        case reasoningEffort = "reasoning_effort"
        case gitRepo = "git_repo"
        case gitBranch = "git_branch"
        case gitPRNumber = "git_pr_number"
        case gitPRURL = "git_pr_url"
        case unread
        case pinned
        case archived
        case latestEventSeq = "latest_event_seq"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastAttentionAt = "last_attention_at"
        case completedAt = "completed_at"
        case worker
        case todo
        case childTally = "child_tally"
        case children
    }

    init(
        id: String,
        title: String,
        status: String = "idle",
        overviewState: String = "idle",
        parentThreadID: String? = nil,
        sourceType: String? = nil,
        sourceID: String? = nil,
        ownerUserID: String? = nil,
        ownerDisplayName: String? = nil,
        agent: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        gitRepo: String? = nil,
        gitBranch: String? = nil,
        gitPRNumber: Int? = nil,
        gitPRURL: String? = nil,
        unread: Bool = false,
        pinned: Bool = false,
        archived: Bool = false,
        latestEventSeq: Int64 = 0,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        lastAttentionAt: String? = nil,
        completedAt: String? = nil,
        worker: ProjectWorkerProgress? = nil,
        todo: ProjectTodoProgress = .empty,
        childTally: ProjectChildTally? = nil,
        children: [ProjectOverviewThread] = []
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.overviewState = overviewState
        self.parentThreadID = parentThreadID
        self.sourceType = sourceType
        self.sourceID = sourceID
        self.ownerUserID = ownerUserID
        self.ownerDisplayName = ownerDisplayName
        self.agent = agent
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.gitRepo = gitRepo
        self.gitBranch = gitBranch
        self.gitPRNumber = gitPRNumber
        self.gitPRURL = gitPRURL
        self.unread = unread
        self.pinned = pinned
        self.archived = archived
        self.latestEventSeq = latestEventSeq
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastAttentionAt = lastAttentionAt
        self.completedAt = completedAt
        self.worker = worker
        self.todo = todo
        self.childTally = childTally
        self.children = children
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        overviewState = try container.decodeIfPresent(String.self, forKey: .overviewState) ?? "idle"
        let rawParent = try container.decodeIfPresent(String.self, forKey: .parentThreadID)
        parentThreadID = rawParent?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawParent : nil
        sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        ownerUserID = try container.decodeIfPresent(String.self, forKey: .ownerUserID)
        ownerDisplayName = try container.decodeIfPresent(String.self, forKey: .ownerDisplayName)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        gitRepo = try container.decodeIfPresent(String.self, forKey: .gitRepo)
        gitBranch = try container.decodeIfPresent(String.self, forKey: .gitBranch)
        gitPRNumber = try container.decodeIfPresent(Int.self, forKey: .gitPRNumber)
        gitPRURL = try container.decodeIfPresent(String.self, forKey: .gitPRURL)
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        latestEventSeq = try container.decodeIfPresent(Int64.self, forKey: .latestEventSeq) ?? 0
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        lastAttentionAt = try container.decodeIfPresent(String.self, forKey: .lastAttentionAt)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
        worker = try container.decodeIfPresent(ProjectWorkerProgress.self, forKey: .worker)
        todo = try container.decodeIfPresent(ProjectTodoProgress.self, forKey: .todo) ?? .empty
        childTally = try container.decodeIfPresent(ProjectChildTally.self, forKey: .childTally)
        children = try container.decodeIfPresent([ProjectOverviewThread].self, forKey: .children) ?? []
    }

    var stateKind: ProjectOverviewState {
        ProjectOverviewState(raw: overviewState)
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled chat" : trimmed
    }
}

nonisolated struct ProjectCoordinatorOverview: Codable, Equatable, Hashable, Sendable {
    var botID: String
    var threadID: String
    var name: String
    var avatar: BotAvatar?
    var agent: String?
    var model: String?
    var reasoningEffort: String?
    var status: String
    var thinking: Bool
    var unread: Bool
    var preview: String?
    var worker: ProjectWorkerProgress?
    var todo: ProjectTodoProgress
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case botID = "bot_id"
        case threadID = "thread_id"
        case name
        case avatar
        case agent
        case model
        case reasoningEffort = "reasoning_effort"
        case status
        case thinking
        case unread
        case preview
        case worker
        case todo
        case updatedAt = "updated_at"
    }

    init(
        botID: String,
        threadID: String,
        name: String,
        avatar: BotAvatar? = nil,
        agent: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        status: String = "idle",
        thinking: Bool = false,
        unread: Bool = false,
        preview: String? = nil,
        worker: ProjectWorkerProgress? = nil,
        todo: ProjectTodoProgress = .empty,
        updatedAt: String? = nil
    ) {
        self.botID = botID
        self.threadID = threadID
        self.name = name
        self.avatar = avatar
        self.agent = agent
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.status = status
        self.thinking = thinking
        self.unread = unread
        self.preview = preview
        self.worker = worker
        self.todo = todo
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        botID = try container.decode(String.self, forKey: .botID)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID) ?? botID
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Coordinator"
        avatar = try? container.decodeIfPresent(BotAvatar.self, forKey: .avatar)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        thinking = try container.decodeIfPresent(Bool.self, forKey: .thinking) ?? false
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        preview = try container.decodeIfPresent(String.self, forKey: .preview)
        worker = try container.decodeIfPresent(ProjectWorkerProgress.self, forKey: .worker)
        todo = try container.decodeIfPresent(ProjectTodoProgress.self, forKey: .todo) ?? .empty
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var isWorking: Bool {
        status == "running" || thinking || (worker?.isWorking == true)
    }
}

nonisolated struct ProjectOverviewRoutine: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var prompt: String?
    var status: String
    var effectiveStatus: String
    var running: Bool
    var schedule: BotRoutine.Schedule?
    var trigger: BotRoutine.Trigger?
    var whenMissed: String?
    var thread: String?
    var nextRunAt: String?
    var lastRunStatus: RunStatus?
    var blocked: String?
    var botID: String?
    var spaceID: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case prompt
        case status
        case effectiveStatus = "effective_status"
        case running
        case schedule
        case trigger
        case whenMissed = "when_missed"
        case thread
        case nextRunAt = "next_run_at"
        case lastRunStatus = "last_run_status"
        case blocked
        case botID = "bot_id"
        case spaceID = "space_id"
    }

    init(
        id: String,
        name: String,
        prompt: String? = nil,
        status: String = "active",
        effectiveStatus: String = "active",
        running: Bool = false,
        schedule: BotRoutine.Schedule? = nil,
        trigger: BotRoutine.Trigger? = nil,
        whenMissed: String? = nil,
        thread: String? = nil,
        nextRunAt: String? = nil,
        lastRunStatus: RunStatus? = nil,
        blocked: String? = nil,
        botID: String? = nil,
        spaceID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.status = status
        self.effectiveStatus = effectiveStatus
        self.running = running
        self.schedule = schedule
        self.trigger = trigger
        self.whenMissed = whenMissed
        self.thread = thread
        self.nextRunAt = nextRunAt
        self.lastRunStatus = lastRunStatus
        self.blocked = blocked
        self.botID = botID
        self.spaceID = spaceID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Routine"
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        let decodedStatus = try container.decodeIfPresent(String.self, forKey: .status) ?? "active"
        status = decodedStatus
        effectiveStatus = try container.decodeIfPresent(String.self, forKey: .effectiveStatus) ?? decodedStatus
        running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
        schedule = try? container.decodeIfPresent(BotRoutine.Schedule.self, forKey: .schedule)
        let decodedTrigger = try? container.decodeIfPresent(BotRoutine.Trigger.self, forKey: .trigger)
        trigger = decodedTrigger?.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? decodedTrigger : nil
        whenMissed = try container.decodeIfPresent(String.self, forKey: .whenMissed)
        thread = try container.decodeIfPresent(String.self, forKey: .thread)
        nextRunAt = try container.decodeIfPresent(String.self, forKey: .nextRunAt)
        lastRunStatus = try container.decodeIfPresent(RunStatus.self, forKey: .lastRunStatus)
        blocked = try container.decodeIfPresent(String.self, forKey: .blocked)
        botID = try container.decodeIfPresent(String.self, forKey: .botID)
        spaceID = try container.decodeIfPresent(String.self, forKey: .spaceID)
    }

    var isEffectivelyPaused: Bool {
        effectiveStatus == "paused"
    }

    var isOwnPaused: Bool {
        status == "paused"
    }

    var timingDescription: String {
        let routine = BotRoutine(
            id: id,
            name: name,
            prompt: prompt,
            status: effectiveStatus,
            schedule: schedule,
            trigger: trigger,
            whenMissed: whenMissed,
            thread: thread,
            nextRunAt: nextRunAt,
            lastRunStatus: lastRunStatus,
            blocked: blocked
        )
        let summary = routine.when
        return summary.isEmpty ? (isEffectivelyPaused ? "Paused" : "Scheduled") : summary
    }
}
