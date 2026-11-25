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

    var displayTitle: String {
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return request
    }

    var isRunning: Bool {
        moving == true || threads?.contains { $0.state == "working" || $0.state == "background" } == true
    }

    var standing: String? {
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
        let direct = (threads ?? []).filter { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !direct.isEmpty else { return [] }

        var directByID: [String: BotTaskThread] = [:]
        var uniqueDirect: [BotTaskThread] = []
        for thread in direct where directByID[thread.id] == nil {
            directByID[thread.id] = thread
            uniqueDirect.append(thread)
        }

        var sessionsByParent: [String: [JazSession]] = [:]
        var seenSessions: Set<String> = []
        for session in sessions {
            guard session.sourceType != "memory_search",
                  let parentID = session.parentID,
                  !parentID.isEmpty,
                  seenSessions.insert(session.id).inserted
            else { continue }
            sessionsByParent[parentID, default: []].append(session)
        }
        for parentID in sessionsByParent.keys {
            sessionsByParent[parentID]?.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        }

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
            for item in started[parentID] ?? [] {
                guard let childID = item.threadID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !childID.isEmpty,
                      childID != parentID
                else { continue }
                nestedChildIDs.insert(childID)
                queue.append(childID)
            }
            for session in sessionsByParent[parentID] ?? [] where session.id != parentID {
                nestedChildIDs.insert(session.id)
                queue.append(session.id)
            }
        }

        var rows: [BotTaskConnectedThread] = []
        var visited: Set<String> = []

        func appendDirect(_ thread: BotTaskThread, depth: Int) {
            guard visited.insert(thread.id).inserted else { return }
            rows.append(BotTaskConnectedThread(id: thread.id, depth: depth, presentation: .direct(thread)))
            appendChildren(of: thread.id, depth: depth + 1)
        }

        func appendChildren(of parentID: String, depth: Int) {
            for item in started[parentID] ?? [] {
                guard let childID = item.threadID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !childID.isEmpty
                else { continue }
                if let directThread = directByID[childID] {
                    appendDirect(directThread, depth: depth)
                } else if visited.insert(childID).inserted {
                    rows.append(BotTaskConnectedThread(id: childID, depth: depth, presentation: .started(item)))
                    appendChildren(of: childID, depth: depth + 1)
                }
            }
            for session in sessionsByParent[parentID] ?? [] {
                if let directThread = directByID[session.id] {
                    appendDirect(directThread, depth: depth)
                } else if visited.insert(session.id).inserted {
                    rows.append(BotTaskConnectedThread(id: session.id, depth: depth, presentation: .session(session)))
                    appendChildren(of: session.id, depth: depth + 1)
                }
            }
        }

        for thread in uniqueDirect where !nestedChildIDs.contains(thread.id) {
            appendDirect(thread, depth: 0)
        }
        // Any remaining direct thread (e.g. a cycle between direct threads)
        // still appears at root depth so nothing is dropped.
        for thread in uniqueDirect where !visited.contains(thread.id) {
            appendDirect(thread, depth: 0)
        }
        return rows
    }
}

nonisolated struct BotTaskConnectedThread: Identifiable, Hashable, Sendable {
    enum Presentation: Hashable, Sendable {
        case direct(BotTaskThread)
        case started(BotActivityItem)
        case session(JazSession)
    }

    var id: String
    var depth: Int
    var presentation: Presentation
}

nonisolated struct BotTaskThread: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var state: String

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
