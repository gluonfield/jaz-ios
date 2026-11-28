import Foundation

struct SessionListItem: Identifiable, Hashable, Sendable {
    var session: JazSession
    var child: Bool

    var id: String { session.id }
}

struct SessionProjectGroup: Identifiable, Hashable, Sendable {
    var key: String
    var label: String
    var items: [SessionListItem]

    var id: String { key }
}

struct SessionDisplaySection: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case pinned
        case project
        case ungrouped
    }

    var kind: Kind
    var key: String
    var label: String?
    var items: [SessionListItem]
    var total: Int

    var id: String { key }
    var canExpand: Bool { items.count < total }
}

enum SessionGrouping {
    static let projectSessionLimit = 5
    static let defaultSessionLimit = 5

    static func groupForDisplay(_ sessions: [JazSession]) -> [SessionListItem] {
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var children: [String: [JazSession]] = [:]
        var roots: [JazSession] = []

        for session in sessions {
            if let parentID = session.parentID,
               parentID != session.id,
               byID[parentID] != nil {
                children[parentID, default: []].append(session)
            } else {
                roots.append(session)
            }
        }

        var groupTimes: [String: TimeInterval] = [:]
        func groupTime(_ session: JazSession, visiting: Set<String> = []) -> TimeInterval {
            if let cached = groupTimes[session.id] { return cached }
            if visiting.contains(session.id) { return sessionTime(session) }
            var nextVisiting = visiting
            nextVisiting.insert(session.id)
            var latest = sessionTime(session)
            for child in children[session.id] ?? [] {
                latest = max(latest, groupTime(child, visiting: nextVisiting))
            }
            groupTimes[session.id] = latest
            return latest
        }

        func compareGroups(_ lhs: JazSession, _ rhs: JazSession) -> Bool {
            let left = groupTime(lhs)
            let right = groupTime(rhs)
            if left != right { return left > right }
            return compareSessions(lhs, rhs)
        }

        var ordered: [SessionListItem] = []
        var emitted: Set<String> = []
        func append(_ session: JazSession, child isChild: Bool) {
            guard !emitted.contains(session.id) else { return }
            emitted.insert(session.id)
            ordered.append(SessionListItem(session: session, child: isChild))
            for nested in (children[session.id] ?? []).sorted(by: compareGroups) {
                append(nested, child: true)
            }
        }

        for root in roots.sorted(by: compareGroups) {
            append(root, child: false)
        }
        for session in sessions.sorted(by: compareGroups) {
            append(session, child: false)
        }
        return ordered
    }

    static func displaySections(
        from items: [SessionListItem],
        projects: [Project],
        spaces: [CloudSpace] = [],
        expandedProjectKeys: Set<String>
    ) -> [SessionDisplaySection] {
        var sections: [SessionDisplaySection] = []

        let pinnedItems = withLocalChildState(items.filter { $0.session.pinned == true })
        if !pinnedItems.isEmpty {
            sections.append(SessionDisplaySection(
                kind: .pinned,
                key: "pinned",
                label: "Pinned",
                items: pinnedItems,
                total: pinnedItems.count
            ))
        }

        let unpinned = items.filter { $0.session.pinned != true }
        let groupedResult: (groups: [SessionProjectGroup], ungrouped: [SessionListItem]) =
            if projects.isEmpty, !spaces.isEmpty {
                sessionsBySpace(items: unpinned, spaces: spaces)
            } else {
                sessionsBySavedProject(items: unpinned, projects: projects)
            }

        var projectSections = groupedResult.groups.map { group in
            let expanded = expandedProjectKeys.contains(group.key)
            return SessionDisplaySection(
                kind: .project,
                key: group.key,
                label: group.label,
                items: expanded ? group.items : Array(group.items.prefix(projectSessionLimit)),
                total: group.items.count
            )
        }

        if !groupedResult.ungrouped.isEmpty {
            let recentSection = SessionDisplaySection(
                kind: .ungrouped,
                key: "ungrouped",
                label: nil,
                items: Array(groupedResult.ungrouped.prefix(defaultSessionLimit)),
                total: groupedResult.ungrouped.count
            )

            let recentTime = latestSessionTime(in: groupedResult.ungrouped)
            let insertionIndex = groupedResult.groups.firstIndex { group in
                recentTime > latestSessionTime(in: group.items)
            } ?? projectSections.endIndex
            projectSections.insert(recentSection, at: insertionIndex)
        }

        sections.append(contentsOf: projectSections)

        return sections
    }

    private static func sessionsBySpace(
        items: [SessionListItem],
        spaces: [CloudSpace]
    ) -> (groups: [SessionProjectGroup], ungrouped: [SessionListItem]) {
        let spaceIDs = Set(spaces.map(\.id))
        var groupedItems: [String: [SessionListItem]] = [:]
        var ungrouped: [SessionListItem] = []

        for item in items {
            if let spaceID = item.session.spaceID, spaceIDs.contains(spaceID) {
                groupedItems[spaceID, default: []].append(item)
            } else {
                ungrouped.append(item)
            }
        }

        let groups = spaces.compactMap { space -> SessionProjectGroup? in
            guard let spaceItems = groupedItems[space.id], !spaceItems.isEmpty else { return nil }
            return SessionProjectGroup(
                key: space.id,
                label: space.name,
                items: withLocalChildState(spaceItems)
            )
        }

        return (groups, withLocalChildState(ungrouped))
    }

    private static func compareSessions(_ lhs: JazSession, _ rhs: JazSession) -> Bool {
        let left = sessionTime(lhs)
        let right = sessionTime(rhs)
        if left != right { return left > right }
        return lhs.id < rhs.id
    }

    private static func sessionTime(_ session: JazSession) -> TimeInterval {
        session.attentionDate?.timeIntervalSince1970 ?? 0
    }

    private static func latestSessionTime(in items: [SessionListItem]) -> TimeInterval {
        items.map { sessionTime($0.session) }.max() ?? 0
    }

    private static func sessionsBySavedProject(
        items: [SessionListItem],
        projects: [Project]
    ) -> (groups: [SessionProjectGroup], ungrouped: [SessionListItem]) {
        let resolver = SessionProjectResolver(items: items, projects: projects)

        var groupedItems: [String: [SessionListItem]] = [:]
        var ungrouped: [SessionListItem] = []

        for item in items {
            guard let project = resolver.project(for: item) else {
                ungrouped.append(item)
                continue
            }
            groupedItems[project.path, default: []].append(item)
        }

        let groups = projects.compactMap { project -> SessionProjectGroup? in
            guard let items = groupedItems[project.path], !items.isEmpty else { return nil }
            return SessionProjectGroup(
                key: project.path,
                label: project.name,
                items: withLocalChildState(items)
            )
        }

        return (groups, withLocalChildState(ungrouped))
    }

    private static func withLocalChildState(_ items: [SessionListItem]) -> [SessionListItem] {
        let ids = Set(items.map(\.session.id))
        return items.map { item in
            let isLocalChild = item.child
                && item.session.parentID.map { ids.contains($0) } == true
            return SessionListItem(session: item.session, child: isLocalChild)
        }
    }

    /// Resolves one project for each connected parent/child hierarchy. All
    /// members then use that path for grouping.
    private struct SessionProjectResolver {
        private let projectsByPath: [String: Project]
        private let pathBySessionID: [String: String]

        init(items: [SessionListItem], projects: [Project]) {
            projectsByPath = Dictionary(
                projects.map { ($0.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let itemsByID = Dictionary(
                items.map { ($0.session.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            var membersByComponent: [String: [SessionListItem]] = [:]
            for item in items {
                let componentID = Self.componentID(for: item, itemsByID: itemsByID)
                membersByComponent[componentID, default: []].append(item)
            }

            var resolved: [String: String] = [:]
            for members in membersByComponent.values {
                let ordered = members.sorted {
                    let leftDepth = Self.depth(of: $0, itemsByID: itemsByID)
                    let rightDepth = Self.depth(of: $1, itemsByID: itemsByID)
                    if leftDepth != rightDepth { return leftDepth < rightDepth }
                    return $0.session.id < $1.session.id
                }
                let path = ordered.lazy
                    .compactMap { item -> String? in
                        let value = item.session.runtimeRef?.projectPath?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        return value?.isEmpty == false ? value : nil
                    }
                    .first
                    ?? ordered.lazy
                    .compactMap { item -> String? in
                        let value = item.session.runtimeRef?.cwd?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        return value?.isEmpty == false ? value : nil
                    }
                    .first
                    ?? ""
                for item in members {
                    resolved[item.session.id] = path
                }
            }
            pathBySessionID = resolved
        }

        func project(for item: SessionListItem) -> Project? {
            projectsByPath[path(for: item)]
        }

        func path(for item: SessionListItem) -> String {
            pathBySessionID[item.session.id] ?? ""
        }

        private static func componentID(
            for item: SessionListItem,
            itemsByID: [String: SessionListItem]
        ) -> String {
            var current = item
            var visited: Set<String> = []
            while let parentID = current.session.parentID {
                if visited.contains(parentID) {
                    return (visited.union([current.session.id, parentID])).min() ?? item.session.id
                }
                guard let parent = itemsByID[parentID] else { return parentID }
                visited.insert(current.session.id)
                current = parent
            }
            return current.session.id
        }

        private static func depth(
            of item: SessionListItem,
            itemsByID: [String: SessionListItem]
        ) -> Int {
            var current = item
            var visited: Set<String> = []
            var depth = 0
            while let parentID = current.session.parentID,
                  let parent = itemsByID[parentID],
                  visited.insert(current.session.id).inserted {
                depth += 1
                current = parent
            }
            return depth
        }
    }
}
