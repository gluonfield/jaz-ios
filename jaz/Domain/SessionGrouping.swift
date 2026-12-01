import Foundation

struct SessionListItem: Identifiable, Hashable, Sendable {
    var session: JazSession
    /// The row sits in its parent's block: the parent is in the same list,
    /// above it, with only the parent's other descendants in between.
    var child: Bool

    var id: String { session.id }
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

    /// Lists threads family by family, as desktop's sidebar does: the family
    /// with the latest activity first, each thread followed depth-first by its
    /// children, newest first. A thread is a child only when its parent is in
    /// `sessions`, so every child row sits in its parent's block. A thread
    /// whose parent is absent, or that closes a loop, starts its own family.
    static func groupForDisplay(_ sessions: [JazSession]) -> [SessionListItem] {
        SessionForest(sessions).listItems
    }

    /// Splits threads into Pinned, then project or space sections with Recent
    /// placed among them by activity. Families never split: a pinned thread
    /// takes its descendants into Pinned, and each family joins one project
    /// or space. Each section is ordered on its own threads, so a thread
    /// whose parent sits in another section is a root placed by its own time.
    static func displaySections(
        from sessions: [JazSession],
        projects: [Project],
        spaces: [CloudSpace] = [],
        expandedProjectKeys: Set<String>,
        includeEmptySpaces: Bool = false
    ) -> [SessionDisplaySection] {
        let forest = SessionForest(sessions)
        let pinnedIDs = forest.pinnedIDs
        let scheme = SectionScheme(projects: projects, spaces: spaces)

        var grouped: [String: [JazSession]] = [:]
        var ungrouped: [JazSession] = []
        for family in forest.families {
            let members = family.filter { !pinnedIDs.contains($0.id) }
            if let key = scheme.key(for: members) {
                grouped[key, default: []].append(contentsOf: members)
            } else {
                ungrouped.append(contentsOf: members)
            }
        }

        var sections: [SessionDisplaySection] = []
        let pinned = forest.sessions.filter { pinnedIDs.contains($0.id) }
        if !pinned.isEmpty {
            sections.append(section(.pinned, key: "pinned", label: "Pinned", sessions: pinned, limit: .max))
        }

        let groupSections = scheme.groups.compactMap { group -> (section: SessionDisplaySection, latest: TimeInterval)? in
            let members = grouped[group.key] ?? []
            guard !members.isEmpty || (includeEmptySpaces && scheme.isSpaces) else { return nil }
            let limit = expandedProjectKeys.contains(group.key) ? Int.max : projectSessionLimit
            return (
                section(.project, key: group.key, label: group.label, sessions: members, limit: limit),
                latestSessionTime(in: members)
            )
        }
        var orderedGroups = groupSections.map(\.section)
        if !ungrouped.isEmpty {
            let recentTime = latestSessionTime(in: ungrouped)
            let insertionIndex = groupSections.firstIndex { recentTime > $0.latest } ?? orderedGroups.endIndex
            orderedGroups.insert(
                section(.ungrouped, key: "ungrouped", label: nil, sessions: ungrouped, limit: defaultSessionLimit),
                at: insertionIndex
            )
        }
        sections.append(contentsOf: orderedGroups)
        return sections
    }

    private static func section(
        _ kind: SessionDisplaySection.Kind,
        key: String,
        label: String?,
        sessions: [JazSession],
        limit: Int
    ) -> SessionDisplaySection {
        let items = groupForDisplay(sessions)
        return SessionDisplaySection(
            kind: kind,
            key: key,
            label: label,
            items: Array(items.prefix(limit)),
            total: items.count
        )
    }

    fileprivate static func sessionTime(_ session: JazSession) -> TimeInterval {
        session.attentionDate?.timeIntervalSince1970 ?? 0
    }

    private static func latestSessionTime(in sessions: [JazSession]) -> TimeInterval {
        sessions.map { sessionTime($0) }.max() ?? 0
    }
}

/// Where unpinned families go: Local projects, or Cloud spaces when there
/// are no projects.
private enum SectionScheme {
    case projects([Project])
    case spaces([CloudSpace])

    init(projects: [Project], spaces: [CloudSpace]) {
        self = projects.isEmpty && !spaces.isEmpty ? .spaces(spaces) : .projects(projects)
    }

    var isSpaces: Bool {
        if case .spaces = self { return true }
        return false
    }

    var groups: [(key: String, label: String)] {
        switch self {
        case let .projects(projects):
            projects.map { ($0.path, $0.name) }
        case let .spaces(spaces):
            spaces.map { ($0.id, $0.name) }
        }
    }

    /// The group a family joins, read from its threads shallowest first: the
    /// first project path, else the first working directory, or the first
    /// space. Nil when that is not one of the groups.
    func key(for family: [JazSession]) -> String? {
        let key = switch self {
        case .projects:
            Self.first(\.runtimeRef?.projectPath, in: family) ?? Self.first(\.runtimeRef?.cwd, in: family)
        case .spaces:
            Self.first(\.spaceID, in: family)
        }
        return groups.contains { $0.key == key } ? key : nil
    }

    private static func first(_ value: KeyPath<JazSession, String?>, in family: [JazSession]) -> String? {
        family.lazy.compactMap { $0[keyPath: value]?.trimmed.nilIfEmpty }.first
    }
}

/// Threads as a forest. A thread's parent counts only when it is in the list
/// and is not the thread itself; a loop of parents is cut at its smallest ID.
/// Duplicate IDs keep their first record. Siblings, and roots, are in display
/// order: latest family activity first, then the thread's own, then ID.
private struct SessionForest {
    let sessions: [JazSession]
    private let ids: Set<String>
    private let childrenByID: [String: [JazSession]]
    private let roots: [JazSession]

    init(_ input: [JazSession]) {
        var ids: Set<String> = []
        let sessions = input.filter { ids.insert($0.id).inserted }

        var parentByID: [String: String] = [:]
        for session in sessions {
            if let parentID = session.parentID, parentID != session.id, ids.contains(parentID) {
                parentByID[session.id] = parentID
            }
        }
        Self.cutLoops(in: &parentByID, order: sessions.map(\.id))

        var children: [String: [JazSession]] = [:]
        var roots: [JazSession] = []
        for session in sessions {
            if let parentID = parentByID[session.id] {
                children[parentID, default: []].append(session)
            } else {
                roots.append(session)
            }
        }

        var familyTimes: [String: TimeInterval] = [:]
        func familyTime(_ session: JazSession) -> TimeInterval {
            if let cached = familyTimes[session.id] { return cached }
            let latest = (children[session.id] ?? []).reduce(SessionGrouping.sessionTime(session)) {
                max($0, familyTime($1))
            }
            familyTimes[session.id] = latest
            return latest
        }
        func precedes(_ lhs: JazSession, _ rhs: JazSession) -> Bool {
            let leftFamily = familyTime(lhs)
            let rightFamily = familyTime(rhs)
            if leftFamily != rightFamily { return leftFamily > rightFamily }
            let left = SessionGrouping.sessionTime(lhs)
            let right = SessionGrouping.sessionTime(rhs)
            if left != right { return left > right }
            return lhs.id < rhs.id
        }

        self.sessions = sessions
        self.ids = ids
        childrenByID = children.mapValues { $0.sorted(by: precedes) }
        self.roots = roots.sorted(by: precedes)
    }

    /// Roots in display order, each followed depth-first by its descendants.
    var listItems: [SessionListItem] {
        var items: [SessionListItem] = []
        items.reserveCapacity(sessions.count)
        func append(_ session: JazSession, child: Bool) {
            items.append(SessionListItem(session: session, child: child))
            for nested in childrenByID[session.id] ?? [] {
                append(nested, child: true)
            }
        }
        for root in roots {
            append(root, child: false)
        }
        return items
    }

    /// Threads that are pinned or sit under a pinned thread.
    var pinnedIDs: Set<String> {
        var pinned: Set<String> = []
        func visit(_ session: JazSession, underPinned: Bool) {
            let isPinned = underPinned || session.pinned == true
            if isPinned { pinned.insert(session.id) }
            for nested in childrenByID[session.id] ?? [] {
                visit(nested, underPinned: isPinned)
            }
        }
        for root in roots {
            visit(root, underPinned: false)
        }
        return pinned
    }

    /// Each family's threads breadth-first, shallowest first and siblings in
    /// display order. Roots that name the same absent parent are one family,
    /// so they stay together when that parent is not in the list.
    var families: [[JazSession]] {
        enum FamilyKey: Hashable {
            case root(String)
            case absentParent(String)
        }
        var familyRoots: [[JazSession]] = []
        var indexByKey: [FamilyKey: Int] = [:]
        for root in roots {
            let key: FamilyKey = if let parentID = root.parentID, !ids.contains(parentID) {
                .absentParent(parentID)
            } else {
                .root(root.id)
            }
            if let index = indexByKey[key] {
                familyRoots[index].append(root)
            } else {
                indexByKey[key] = familyRoots.count
                familyRoots.append([root])
            }
        }
        return familyRoots.map { rootsOfFamily in
            var members: [JazSession] = []
            var level = rootsOfFamily
            while !level.isEmpty {
                members.append(contentsOf: level)
                level = level.flatMap { childrenByID[$0.id] ?? [] }
            }
            return members
        }
    }

    private static func cutLoops(in parentByID: inout [String: String], order: [String]) {
        var settled: Set<String> = []
        for start in order {
            var path: [String] = []
            var positions: [String: Int] = [:]
            var current: String? = start
            while let id = current, !settled.contains(id) {
                if let position = positions[id] {
                    if let cut = path[position...].min() {
                        parentByID[cut] = nil
                    }
                    break
                }
                positions[id] = path.count
                path.append(id)
                current = parentByID[id]
            }
            settled.formUnion(path)
        }
    }
}
