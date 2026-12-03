import Foundation

// What a bot does and is, beside its chat: its activity and its identity
// files, as the desktop's bot panel reads them.

/// One thing a bot is doing or did: a side chat, a routine run, a message to
/// or from another bot, or a change to its MEMORY.md. `at` is
/// when a running item started, or else when it happened or ended; `title`
/// names the side chat, routine, other bot or file.
nonisolated struct BotActivityItem: Decodable, Identifiable, Hashable, Sendable {
    var kind: BotActivityKind
    var at: String
    var running: Bool?
    var title: String
    var text: String?
    var status: String?
    var threadID: String?
    var loopID: String?
    var task: BotTask?

    enum CodingKeys: String, CodingKey {
        case kind
        case at
        case running
        case title
        case text
        case status
        case threadID = "thread_id"
        case loopID = "loop_id"
        case task
    }

    init(
        kind: BotActivityKind,
        at: String,
        running: Bool? = nil,
        title: String,
        text: String? = nil,
        status: String? = nil,
        threadID: String? = nil,
        loopID: String? = nil,
        task: BotTask? = nil
    ) {
        self.kind = kind
        self.at = at
        self.running = running
        self.title = title
        self.text = text
        self.status = status
        self.threadID = threadID
        self.loopID = loopID
        self.task = task
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? container.decodeIfPresent(BotActivityKind.self, forKey: .kind)) ?? .other
        at = try container.decodeIfPresent(String.self, forKey: .at) ?? ""
        running = try container.decodeIfPresent(Bool.self, forKey: .running)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
        loopID = try container.decodeIfPresent(String.self, forKey: .loopID)
        task = try? container.decodeIfPresent(BotTask.self, forKey: .task)
    }

    /// Stable across polls, so a row keeps its place as new items arrive.
    var id: String {
        "\(kind.rawValue):\(threadID ?? loopID ?? task.map { String($0.id) } ?? title):\(at)"
    }

    var isRunning: Bool {
        running == true
    }

    var date: Date? {
        ISODate.time(at)
    }
}

nonisolated struct BotActivityResponse: Decodable, Equatable, Sendable {
    var items: [BotActivityItem]?
    var owed: [BotTask]?
    var started: [String: [BotActivityItem]]?

    /// Every task: the open ones as the server orders them, then the closed
    /// ones, latest first, each with when it closed.
    var tasks: [BotTaskListing] {
        let open = (owed ?? []).map { BotTaskListing(task: $0) }
        let closed = (items ?? []).compactMap { item in
            item.task.map { BotTaskListing(task: $0, closedAt: item.date) }
        }
        return open + closed
    }

    func task(id: Int) -> BotTaskListing? {
        tasks.first { $0.id == id }
    }

    /// What the bot did besides its tasks: side chats, routine runs,
    /// messages and changes to its files.
    var events: [BotActivityItem] {
        (items ?? []).filter { $0.kind != .task }
    }
}

/// A bot's identity files: who it is, and what it knows.
nonisolated enum BotFileName: CaseIterable, Identifiable, Sendable {
    case agents
    case memory

    var id: Self { self }

    var label: String {
        switch self {
        case .agents: "Agents"
        case .memory: "Memory"
        }
    }

    var about: String {
        switch self {
        case .agents: "Who it is"
        case .memory: "What it knows"
        }
    }
}

/// One identity file; `version` is empty before it is first written.
nonisolated struct BotFile: Hashable, Sendable {
    enum Filename: String, Sendable {
        case bots = "BOTS.md"
        case agents = "AGENTS.md"
        case memory = "MEMORY.md"
        /// Jaz Cloud serves bot identity documents as `"instructions"` and `"memory"`
        /// (and accepts `"bots"` as an alias for instructions on PUT).
        case instructions = "instructions"
        case cloudBots = "bots"
        case cloudMemory = "memory"

        init?(wireName: String) {
            let trimmed = wireName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exact = Filename(rawValue: trimmed) {
                self = exact
                return
            }
            switch trimmed.lowercased() {
            case "bots.md":
                self = .bots
            case "agents.md":
                self = .agents
            case "memory.md":
                self = .memory
            case "instructions":
                self = .instructions
            case "bots":
                self = .cloudBots
            case "memory":
                self = .cloudMemory
            default:
                return nil
            }
        }
    }

    let filename: Filename
    let content: String
    let version: String
    let updatedAt: String?

    var name: BotFileName {
        switch filename {
        case .bots, .agents, .instructions, .cloudBots: .agents
        case .memory, .cloudMemory: .memory
        }
    }

    var updatedDate: Date? {
        ISODate.time(updatedAt)
    }
}

/// How an activity item reads as a row and what it opens, as the desktop's
/// Activity tab: a side chat opens its thread, a routine its details, a file
/// its editor, and a message between bots shows in full.
nonisolated struct BotActivityEntry: Hashable, Sendable {
    enum Target: Hashable, Sendable {
        case thread(String)
        case routine(String)
        case file(BotFileName)
        case message
    }

    var title: String
    var detail: String?
    var failed = false
    var target: Target?

    init(_ item: BotActivityItem) {
        switch item.kind {
        case .sideChat:
            failed = item.status == "error"
            title = item.title.isEmpty ? "Side chat" : item.title
            detail = failed ? "Side chat · failed" : "Side chat"
            target = item.threadID.map(Target.thread)
        case .routine:
            let run = item.status.flatMap(RunStatus.init(rawValue:))
            failed = run == .error
            title = item.title
            detail = switch run {
            case .error: item.text.flatMap { $0.isEmpty ? nil : $0 } ?? run?.label
            case .skipped, .cancelled: run?.label
            default: "Routine"
            }
            target = item.loopID.map(Target.routine)
        case .messageSent, .messageReceived:
            title = item.kind == .messageSent ? "Messaged \(item.title)" : "Message from \(item.title)"
            detail = item.text
            target = item.text?.isEmpty == false ? .message : nil
        case .fileChanged:
            title = "Learned something new"
            detail = "Memory"
            target = .file(.memory)
        case .fileEdited:
            title = "You edited Memory"
            target = .file(.memory)
        // A task shows in the task list, under its state.
        case .task, .commitment, .unreachable, .other:
            title = item.title
        }
    }
}
