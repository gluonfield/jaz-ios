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

    static func filterItems(
        _ items: [SessionListItem],
        projects: [Project],
        query: String
    ) -> [SessionListItem] {
        let tokens = searchTokens(query)
        guard !tokens.isEmpty else { return items }

        var projectsByPath: [String: Project] = [:]
        for project in projects where projectsByPath[project.path] == nil {
            projectsByPath[project.path] = project
        }
        return items.filter { item in
            let searchable = searchableText(for: item, projectsByPath: projectsByPath)
            return tokens.allSatisfy { token in
                searchable.localizedStandardContains(token) ||
                    FuzzyMatcher.match(query: token, candidate: searchable) != nil
            }
        }
    }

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

    /// Stable pinned-first ordering for the flat (sort-by-date) list: pinned
    /// threads move to the top while each partition keeps its existing date order.
    static func pinnedFirst(_ items: [SessionListItem]) -> [SessionListItem] {
        items.filter { $0.session.pinned == true } + items.filter { $0.session.pinned != true }
    }

    static func displaySections(
        from items: [SessionListItem],
        projects: [Project],
        expandedKeys: Set<String>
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

        let savedProjectSections = sessionsBySavedProject(
            items: items.filter { $0.session.pinned != true },
            projects: projects
        )

        for group in savedProjectSections.groups {
            let expanded = expandedKeys.contains(group.key)
            sections.append(SessionDisplaySection(
                kind: .project,
                key: group.key,
                label: group.label,
                items: expanded ? group.items : Array(group.items.prefix(projectSessionLimit)),
                total: group.items.count
            ))
        }

        if !savedProjectSections.ungrouped.isEmpty {
            let expanded = expandedKeys.contains("ungrouped")
            sections.append(SessionDisplaySection(
                kind: .ungrouped,
                key: "ungrouped",
                label: nil,
                items: expanded
                    ? savedProjectSections.ungrouped
                    : Array(savedProjectSections.ungrouped.prefix(defaultSessionLimit)),
                total: savedProjectSections.ungrouped.count
            ))
        }

        return sections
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

    private static func sessionsBySavedProject(
        items: [SessionListItem],
        projects: [Project]
    ) -> (groups: [SessionProjectGroup], ungrouped: [SessionListItem]) {
        var projectByPath: [String: Project] = [:]
        for project in projects where projectByPath[project.path] == nil {
            projectByPath[project.path] = project
        }

        var groupedItems: [String: [SessionListItem]] = [:]
        var ungrouped: [SessionListItem] = []

        for item in items {
            guard let project = projectByPath[sessionProjectPath(item)] else {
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

    private static func sessionProjectPath(_ item: SessionListItem) -> String {
        if let projectPath = item.session.runtimeRef?.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !projectPath.isEmpty {
            return projectPath
        }
        return item.session.runtimeRef?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func searchTokens(_ query: String) -> [String] {
        query
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func searchableText(for item: SessionListItem, projectsByPath: [String: Project]) -> String {
        let session = item.session
        let projectPath = sessionProjectPath(item)
        let project = projectsByPath[projectPath]
        return [
            session.displayTitle,
            session.title,
            session.slug,
            session.id,
            session.status,
            session.error,
            session.runtime,
            session.runtimeRef?.type,
            session.runtimeRef?.agent,
            session.runtimeRef?.cwd,
            session.runtimeRef?.projectPath,
            session.modelProvider,
            session.model,
            project?.name,
            projectPath,
        ]
        .compactMap { $0?.trimmed }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
