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
        connectedThreads(started: started, sessions: sessions).count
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
        var directByID: [String: BotTaskThread] = [:]
        var uniqueDirect: [BotTaskThread] = []
        for raw in threads ?? [] {
            let id = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, directByID[id] == nil else { continue }
            var normalized = raw
            normalized.id = id
            directByID[id] = normalized
            uniqueDirect.append(normalized)
        }
        guard !uniqueDirect.isEmpty else { return [] }

        let childrenByParent = Self.connectedChildrenByParent(
            started: started,
            sessions: sessions,
            directByID: directByID
        )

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
            for child in childrenByParent[parentID] ?? [] where child.id != parentID {
                nestedChildIDs.insert(child.id)
                queue.append(child.id)
            }
        }

        var rows: [BotTaskConnectedThread] = []
        var visited: Set<String> = []

        func append(_ id: String, presentation: BotTaskConnectedThread.Presentation, depth: Int) {
            guard visited.insert(id).inserted else { return }
            rows.append(BotTaskConnectedThread(id: id, depth: depth, presentation: presentation))
            for child in childrenByParent[id] ?? [] {
                append(child.id, presentation: child.presentation, depth: depth + 1)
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

    private struct ChildEdge {
        var id: String
        var presentation: BotTaskConnectedThread.Presentation
    }

    private static func connectedChildrenByParent(
        started: [String: [BotActivityItem]],
        sessions: [JazSession],
        directByID: [String: BotTaskThread]
    ) -> [String: [ChildEdge]] {
        var children: [String: [ChildEdge]] = [:]
        var seenPerParent: [String: Set<String>] = [:]

        func record(_ edge: ChildEdge, under parentID: String) {
            guard seenPerParent[parentID, default: []].insert(edge.id).inserted else { return }
            children[parentID, default: []].append(edge)
        }

        for (parentID, items) in started {
            for item in items {
                guard let childID = item.threadID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !childID.isEmpty
                else { continue }
                let presentation: BotTaskConnectedThread.Presentation = directByID[childID].map { .thread($0) } ?? .started(item)
                record(ChildEdge(id: childID, presentation: presentation), under: parentID)
            }
        }

        let sortedSessions = sessions
            .filter { $0.sourceType != "memory_search" && $0.parentID?.isEmpty == false }
            .sorted { lhs, rhs in
                let leftDate = ISODate.parse(lhs.createdAt) ?? .distantPast
                let rightDate = ISODate.parse(rhs.createdAt) ?? .distantPast
                if leftDate != rightDate {
                    return leftDate < rightDate
                }
                return lhs.id < rhs.id
            }
        for session in sortedSessions {
            guard let parentID = session.parentID else { continue }
            let thread = directByID[session.id] ?? BotTaskThread(session: session)
            record(ChildEdge(id: session.id, presentation: .thread(thread)), under: parentID)
        }
        return children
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
        started: [String: [BotActivityItem]] = [:],
        sessions: [JazSession] = []
    ) {
        title = task.displayTitle
        titleLineLimit = 1
        status = task.standing
        isRunning = task.isRunning
        connectedThreadCount = task.connectedThreadCount(started: started, sessions: sessions)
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
