import Foundation

nonisolated struct BotTask: Decodable, Identifiable, Hashable, Sendable {
    var id: Int
    var name: String?
    var request: String
    var recipient: String?
    var next: String?
    var status: String
    var dependsOn: [Int]?
    var blocked: Bool?
    var moving: Bool?
    var stalled: Bool?
    var checkAt: String?
    var openedAt: String
    var threads: [BotTaskThread]?

    enum CodingKeys: String, CodingKey {
        case id, name, request, next, status, blocked, moving, stalled, threads
        case recipient = "for"
        case dependsOn = "depends_on"
        case checkAt = "check_at"
        case openedAt = "opened_at"
    }

    var hasExplicitName: Bool {
        guard let name else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var displayTitle: String {
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return Self.conciseRequestTitle(request)
    }

    /// Derives a concise single-clause title from a legacy unnamed task's
    /// request: first non-empty line, stripped of trailing `; done when ...`
    /// criteria, with collapsed whitespace.
    static func conciseRequestTitle(_ request: String) -> String {
        let firstLine = request
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? request
        let clause: String
        if let range = firstLine.range(
            of: #";\s*done when\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            clause = String(firstLine[..<range.lowerBound])
        } else {
            clause = firstLine
        }
        let normalized = collapseWhitespace(clause)
        if !normalized.isEmpty {
            return normalized
        }
        let fallback = collapseWhitespace(firstLine)
        return fallback.isEmpty ? request.trimmingCharacters(in: .whitespacesAndNewlines) : fallback
    }

    private static func collapseWhitespace(_ value: String) -> String {
        value
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    var isRunning: Bool {
        moving == true || threads?.contains { $0.state == "working" || $0.state == "background" } == true
    }

    /// The task's state in a few words and the group it is listed under, as
    /// the desktop's `taskState`.
    var state: BotTaskState {
        switch status {
        case "completed":
            return BotTaskState(label: "Done", group: .done)
        case "cancelled":
            return BotTaskState(label: "Dropped", group: .stopped, saysMoreThanGroup: true)
        case "stopped":
            return BotTaskState(label: "Stopped", group: .stopped)
        case "waiting_for_user":
            return BotTaskState(label: "Waiting for you", group: .waitingForYou)
        default:
            break
        }
        if blocked == true {
            return BotTaskState(label: "Waiting on another task", group: .queued, saysMoreThanGroup: true)
        }
        if moving == true {
            return BotTaskState(label: "Working", group: .inProgress)
        }
        if threads?.contains(where: { $0.state == "finished" || $0.state == "failed" }) == true {
            return BotTaskState(label: "Not delivered yet", group: .inProgress, saysMoreThanGroup: true)
        }
        if stalled == true {
            return BotTaskState(label: "Needs follow-up", group: .inProgress, saysMoreThanGroup: true)
        }
        return status == "pending"
            ? BotTaskState(label: "Not started", group: .queued)
            : BotTaskState(label: "In progress", group: .inProgress)
    }

    /// The bot's latest note on the task: its next step, or why it stopped.
    private var note: String {
        next?.trimmed ?? ""
    }

    /// The task in a couple of lines: its latest note, else what was asked.
    /// Nothing when that only repeats its title.
    var brief: String? {
        let text = Self.brief(note.isEmpty ? request : note)
        return text.isEmpty || text == displayTitle ? nil : text
    }

    /// What was asked and the latest note in full, each only when it says
    /// more than the title and the brief do.
    var fullDetails: [BotTaskDetail] {
        let noteHeading = status == "stopped" || status == "cancelled" ? "Reason" : "Next step"
        let said = [displayTitle, brief]
        return [
            BotTaskDetail(heading: "Request", text: request.trimmed),
            BotTaskDetail(heading: noteHeading, text: note),
        ]
        .filter { !$0.text.isEmpty && !said.contains($0.text) }
    }

    /// A text in a couple of lines, as the desktop's `taskBrief`: its whole
    /// sentences while they fit, else its whole words.
    static func brief(_ text: String, limit: Int = 180) -> String {
        let line = collapseWhitespace(text)
        guard line.count > limit else { return line }
        let cut = line.prefix(limit + 1)
        if let sentences = cut.firstMatch(of: /^.{60,}[.!?](?= )/) {
            return String(sentences.output)
        }
        let words = cut.split(separator: " ").dropLast()
        return words.isEmpty ? "\(line.prefix(limit))…" : "\(words.joined(separator: " "))…"
    }

    /// Every thread connected to this task in display order: directly linked
    /// threads from `threads`, plus any descendant threads spawned under them
    /// (from `activity.started` and fallback `sessions`), deduplicated and
    /// cycle-safe so each thread appears once with a single tap target.
    func connectedThreads(
        started: [String: [BotActivityItem]],
        sessions: [JazSession] = []
    ) -> [BotTaskConnectedThread] {
        BotTaskThreadGraph(started: started, sessions: sessions).connectedThreads(for: self)
    }
}

/// Which thread started which, from the bot's activity and the sessions
/// known here, for laying a task's threads out under their parents.
private nonisolated struct BotTaskThreadGraph: Sendable {
    private enum RawEdge: Sendable {
        case started(id: String, item: BotActivityItem)
        case session(id: String, session: JazSession)

        var id: String {
            switch self {
            case let .started(id, _): id
            case let .session(id, _): id
            }
        }
    }

    private let rawChildrenByParent: [String: [RawEdge]]

    init(started: [String: [BotActivityItem]], sessions: [JazSession] = []) {
        var children: [String: [RawEdge]] = [:]
        var seenPerParent: [String: Set<String>] = [:]

        func record(_ edge: RawEdge, under parentID: String) {
            guard seenPerParent[parentID, default: []].insert(edge.id).inserted else { return }
            children[parentID, default: []].append(edge)
        }

        for (parentID, items) in started {
            for item in items {
                guard let childID = item.threadID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !childID.isEmpty
                else { continue }
                record(.started(id: childID, item: item), under: parentID)
            }
        }

        let datedSessions: [(session: JazSession, parentID: String, createdAt: Date)] = sessions.compactMap { session in
            guard session.sourceType != "memory_search",
                  let parentID = session.parentID,
                  !parentID.isEmpty
            else { return nil }
            return (session, parentID, ISODate.parse(session.createdAt) ?? .distantPast)
        }
        .sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.session.id < rhs.session.id
        }

        for entry in datedSessions {
            record(.session(id: entry.session.id, session: entry.session), under: entry.parentID)
        }
        rawChildrenByParent = children
    }

    func connectedThreads(for task: BotTask) -> [BotTaskConnectedThread] {
        var directByID: [String: BotTaskThread] = [:]
        var uniqueDirect: [BotTaskThread] = []
        for raw in task.threads ?? [] {
            let id = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, directByID[id] == nil else { continue }
            var normalized = raw
            normalized.id = id
            directByID[id] = normalized
            uniqueDirect.append(normalized)
        }
        guard !uniqueDirect.isEmpty else { return [] }

        // Direct threads that are children of another connected thread stay
        // nested under their parent rather than repeating at the top level.
        var nestedChildIDs: Set<String> = []
        var scannedParents: Set<String> = []
        var queue = uniqueDirect.map(\.id)
        var cursor = 0
        while cursor < queue.count {
            let parentID = queue[cursor]
            cursor += 1
            guard scannedParents.insert(parentID).inserted else { continue }
            for child in rawChildrenByParent[parentID] ?? [] where child.id != parentID {
                nestedChildIDs.insert(child.id)
                queue.append(child.id)
            }
        }

        var rows: [BotTaskConnectedThread] = []
        var visited: Set<String> = []

        func presentation(for edge: RawEdge) -> BotTaskConnectedThread.Presentation {
            if let direct = directByID[edge.id] {
                return .thread(direct)
            }
            switch edge {
            case let .started(_, item):
                return .started(item)
            case let .session(_, session):
                return .thread(BotTaskThread(session: session))
            }
        }

        func append(_ id: String, presentation resolved: BotTaskConnectedThread.Presentation, depth: Int) {
            guard visited.insert(id).inserted else { return }
            rows.append(BotTaskConnectedThread(id: id, depth: depth, presentation: resolved))
            for child in rawChildrenByParent[id] ?? [] {
                append(child.id, presentation: presentation(for: child), depth: depth + 1)
            }
        }

        for thread in uniqueDirect where !nestedChildIDs.contains(thread.id) {
            append(thread.id, presentation: .thread(thread), depth: 0)
        }
        // Any remaining direct thread (e.g. a cycle between direct threads)
        // still appears at root depth so nothing is dropped.
        for thread in uniqueDirect where !visited.contains(thread.id) {
            append(thread.id, presentation: .thread(thread), depth: 0)
        }
        return rows
    }
}

nonisolated struct BotTaskConnectedThread: Identifiable, Hashable, Sendable {
    enum Presentation: Hashable, Sendable {
        case thread(BotTaskThread)
        case started(BotActivityItem)
    }

    var id: String
    var depth: Int
    var presentation: Presentation
}

/// The groups a bot's tasks are listed under, in the order they show, as the
/// desktop's `TASK_GROUPS`.
nonisolated enum BotTaskGroup: String, CaseIterable, Identifiable, Sendable {
    case waitingForYou = "Waiting for you"
    case inProgress = "In progress"
    case queued = "Queued"
    case done = "Done"
    case stopped = "Stopped"

    var id: String { rawValue }

    var title: String { rawValue }

    /// Its tasks are over, so they read quieter and a long list of them
    /// shortens.
    var isOver: Bool {
        self == .done || self == .stopped
    }
}

nonisolated struct BotTaskState: Equatable, Sendable {
    var label: String
    var group: BotTaskGroup
    /// The label tells what the group's name does not, so a list shows it.
    var saysMoreThanGroup = false
}

/// One of a task's texts in full, under its heading.
nonisolated struct BotTaskDetail: Identifiable, Hashable, Sendable {
    var heading: String
    var text: String

    var id: String { heading }
}

/// A task in a bot's list of them and, once it has closed, when.
nonisolated struct BotTaskListing: Identifiable, Hashable, Sendable {
    var task: BotTask
    var closedAt: Date?

    var id: Int { task.id }
}

/// The tasks listed under one state.
nonisolated struct BotTaskSection: Identifiable, Hashable, Sendable {
    var group: BotTaskGroup
    var tasks: [BotTaskListing]

    var id: BotTaskGroup { group }

    /// The tasks under their states, in the order the states show. A state
    /// with no task is left out.
    static func sections(_ tasks: [BotTaskListing]) -> [BotTaskSection] {
        let grouped = Dictionary(grouping: tasks, by: \.task.state.group)
        return BotTaskGroup.allCases.compactMap { group in
            grouped[group].map { BotTaskSection(group: group, tasks: $0) }
        }
    }
}

nonisolated struct BotTaskThread: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var state: String

    init(id: String, title: String, state: String) {
        self.id = id
        self.title = title
        self.state = state
    }

    init(session: JazSession) {
        id = session.id
        title = session.displayTitle
        if session.archived == true {
            state = "gone"
        } else if session.status == "running" || session.status == "interrupted" {
            state = "working"
        } else if session.status == "error" {
            state = "failed"
        } else {
            state = session.completedAt != nil ? "finished" : "idle"
        }
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    var isWorking: Bool {
        state == "working" || state == "background"
    }

    var isFailed: Bool {
        state == "failed"
    }

    var label: String {
        switch state {
        case "working": "Working"
        case "background": "Working in the background"
        case "finished": "Finished"
        case "failed": "Failed"
        case "idle": "Not started"
        case "gone": "Archived"
        default: state
        }
    }
}
