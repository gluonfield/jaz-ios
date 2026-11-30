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

    /// Splits a list into Pinned, then project or space sections with Recent
    /// placed among them by activity. Families never split: a pinned thread
    /// takes its descendants into Pinned, and each family joins one project
    /// or space. Each section is ordered again on its own threads, so a thread
    /// whose parent sits in another section is a root placed by its own time.
    static func displaySections(
        from items: [SessionListItem],
        projects: [Project],
        spaces: [CloudSpace] = [],
        expandedProjectKeys: Set<String>
    ) -> [SessionDisplaySection] {
        let forest = SessionForest(items.map(\.session))
        let pinnedIDs = forest.idsInheritingDownward { $0.pinned == true }
        var sections: [SessionDisplaySection] = []

        let pinnedItems = groupForDisplay(forest.sessions.filter { pinnedIDs.contains($0.id) })
        if !pinnedItems.isEmpty {
            sections.append(SessionDisplaySection(
                kind: .pinned,
                key: "pinned",
                label: "Pinned",
                items: pinnedItems,
                total: pinnedItems.count
            ))
        }

        let unpinned = forest.sessions.filter { !pinnedIDs.contains($0.id) }
        let groups: [(key: String, label: String)]
        let keyOrder: [(JazSession) -> String?]
        if projects.isEmpty, !spaces.isEmpty {
            groups = spaces.map { ($0.id, $0.name) }
            keyOrder = [{ $0.spaceID }]
        } else {
            groups = projects.map { ($0.path, $0.name) }
            keyOrder = [{ $0.runtimeRef?.projectPath }, { $0.runtimeRef?.cwd }]
        }
        let routed = forest.route(unpinned, keyOrder: keyOrder, knownKeys: Set(groups.map(\.key)))

        var groupSections = groups.compactMap { group -> SessionDisplaySection? in
            guard let members = routed.grouped[group.key], !members.isEmpty else { return nil }
            let groupItems = groupForDisplay(members)
            return SessionDisplaySection(
                kind: .project,
                key: group.key,
                label: group.label,
                items: expandedProjectKeys.contains(group.key)
                    ? groupItems
                    : Array(groupItems.prefix(projectSessionLimit)),
                total: groupItems.count
            )
        }

        if !routed.ungrouped.isEmpty {
            let recentItems = groupForDisplay(routed.ungrouped)
            let recentTime = latestSessionTime(in: routed.ungrouped)
            let insertionIndex = groupSections.firstIndex { section in
                recentTime > latestSessionTime(in: routed.grouped[section.key] ?? [])
            } ?? groupSections.endIndex
            groupSections.insert(SessionDisplaySection(
                kind: .ungrouped,
                key: "ungrouped",
                label: nil,
                items: Array(recentItems.prefix(defaultSessionLimit)),
                total: recentItems.count
            ), at: insertionIndex)
        }

        sections.append(contentsOf: groupSections)
        return sections
    }

    fileprivate static func sessionTime(_ session: JazSession) -> TimeInterval {
        session.attentionDate?.timeIntervalSince1970 ?? 0
    }

    private static func latestSessionTime(in sessions: [JazSession]) -> TimeInterval {
        sessions.map { sessionTime($0) }.max() ?? 0
    }
}

/// Threads as a forest. A thread's parent counts only when it is in the list
/// and is not the thread itself; a loop of parents is cut at its smallest ID.
/// Duplicate IDs keep their first record.
private struct SessionForest {
    let sessions: [JazSession]
    private let byID: [String: JazSession]
    private let parentByID: [String: String]
    private let childrenByID: [String: [JazSession]]
    private let roots: [JazSession]

    init(_ input: [JazSession]) {
        var seen: Set<String> = []
        let sessions = input.filter { seen.insert($0.id).inserted }
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })

        var parentByID: [String: String] = [:]
        for session in sessions {
            if let parentID = session.parentID, parentID != session.id, byID[parentID] != nil {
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
        self.byID = byID
        self.parentByID = parentByID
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

    /// IDs of the threads that match, together with all their descendants.
    func idsInheritingDownward(_ matches: (JazSession) -> Bool) -> Set<String> {
        var ids: Set<String> = []
        func visit(_ session: JazSession, inherited: Bool) {
            let included = inherited || matches(session)
            if included { ids.insert(session.id) }
            for nested in childrenByID[session.id] ?? [] {
                visit(nested, inherited: included)
            }
        }
        for root in roots {
            visit(root, inherited: false)
        }
        return ids
    }

    /// Sends each family in `members` to one group: the first key found,
    /// shallowest member first, then by ID, trying each key in `keyOrder` in
    /// turn. A family whose key is not in `knownKeys` stays ungrouped. Roots
    /// whose missing parent is the same count as one family, so siblings stay
    /// together when their parent is not in the list.
    func route(
        _ members: [JazSession],
        keyOrder: [(JazSession) -> String?],
        knownKeys: Set<String>
    ) -> (grouped: [String: [JazSession]], ungrouped: [JazSession]) {
        var families: [String: [JazSession]] = [:]
        for session in members {
            families[familyKey(of: session.id), default: []].append(session)
        }

        var keyByFamily: [String: String] = [:]
        for (family, familyMembers) in families {
            let ordered = familyMembers.sorted {
                let leftDepth = depth(of: $0.id)
                let rightDepth = depth(of: $1.id)
                if leftDepth != rightDepth { return leftDepth < rightDepth }
                return $0.id < $1.id
            }
            let key = keyOrder.lazy.compactMap { extract in
                ordered.lazy.compactMap { extract($0)?.trimmed.nilIfEmpty }.first
            }.first
            if let key, knownKeys.contains(key) {
                keyByFamily[family] = key
            }
        }

        var grouped: [String: [JazSession]] = [:]
        var ungrouped: [JazSession] = []
        for session in members {
            if let key = keyByFamily[familyKey(of: session.id)] {
                grouped[key, default: []].append(session)
            } else {
                ungrouped.append(session)
            }
        }
        return (grouped, ungrouped)
    }

    private func root(of id: String) -> String {
        var current = id
        while let parentID = parentByID[current] {
            current = parentID
        }
        return current
    }

    private func depth(of id: String) -> Int {
        var depth = 0
        var current = id
        while let parentID = parentByID[current] {
            depth += 1
            current = parentID
        }
        return depth
    }

    /// The family's root, or the parent it names when that parent is absent.
    /// An absent parent's ID is never a listed thread's ID, so the two cannot
    /// collide.
    private func familyKey(of id: String) -> String {
        let rootID = root(of: id)
        if let missing = byID[rootID]?.parentID, missing != rootID, byID[missing] == nil {
            return missing
        }
        return rootID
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
