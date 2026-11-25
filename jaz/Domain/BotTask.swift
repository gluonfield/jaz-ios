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

    func connectedThreadCount(
        started: [String: [BotActivityItem]],
        sessions: [JazSession] = []
    ) -> Int {
        BotTaskThreadGraph(started: started, sessions: sessions).connectedThreadCount(for: self)
    }

    var isRunning: Bool {
        moving == true || threads?.contains { $0.state == "working" || $0.state == "background" } == true
    }

    var standing: String? {
        Self.standing(for: status)
    }

    static func standing(for status: String) -> String? {
        switch status {
        case "stopped": "Stopped"
        case "waiting_for_user": "Blocked by Human"
        case "completed": "Done"
        case "cancelled": "Dropped"
        default: nil
        }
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

/// Pre-indexed parent->child thread graph built once per bot activity list so
/// rendering many task rows does not repeatedly filter, parse dates, and sort
/// all sessions for every task.
nonisolated struct BotTaskThreadGraph: Sendable {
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

    func connectedThreadCount(for task: BotTask) -> Int {
        connectedThreads(for: task).count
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

nonisolated struct BotTaskRowSummary: Equatable, Sendable {
    var title: String
    var titleLineLimit: Int
    var status: String?
    var isRunning: Bool
    var connectedThreadCount: Int

    init(
        task: BotTask,
        graph: BotTaskThreadGraph
    ) {
        title = task.displayTitle
        titleLineLimit = 1
        status = task.standing
        isRunning = task.isRunning
        connectedThreadCount = graph.connectedThreadCount(for: task)
    }

    init(
        task: BotTask,
        started: [String: [BotActivityItem]] = [:],
        sessions: [JazSession] = []
    ) {
        self.init(
            task: task,
            graph: BotTaskThreadGraph(started: started, sessions: sessions)
        )
    }

    var accessibilityLabel: String {
        var parts = [title]
        if let status {
            parts.append(status)
        } else if isRunning {
            parts.append("Working")
        }
        if connectedThreadCount > 0 {
            parts.append("\(connectedThreadCount) \(connectedThreadCount == 1 ? "thread" : "threads")")
        }
        return parts.joined(separator: ", ")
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
