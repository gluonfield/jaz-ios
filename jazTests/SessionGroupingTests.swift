import XCTest
@testable import jaz

final class SessionGroupingTests: XCTestCase {
    func testChildProjectIsInheritedByParentForGrouping() {
        let project = Project(name: "Quantum Lab", path: "/work/quantum", git: true)
        let parent = SessionListItem(
            session: session(id: "parent", projectPath: nil, parentID: nil),
            child: false
        )
        let child = SessionListItem(
            session: session(id: "child", projectPath: project.path, parentID: parent.id),
            child: true
        )
        let items = [parent, child]

        let sections = SessionGrouping.displaySections(
            from: items,
            projects: [project],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].kind, .project)
        XCTAssertEqual(sections[0].key, project.path)
        XCTAssertEqual(sections[0].items.map(\.id), [parent.id, child.id])
    }

    func testParentExplicitProjectWinsForBothRows() {
        let parentProject = Project(name: "Parent", path: "/work/parent", git: true)
        let childProject = Project(name: "Child", path: "/work/child", git: true)
        let parent = SessionListItem(
            session: session(id: "parent", projectPath: parentProject.path, parentID: nil),
            child: false
        )
        let child = SessionListItem(
            session: session(id: "child", projectPath: childProject.path, parentID: parent.id),
            child: true
        )

        let sections = SessionGrouping.displaySections(
            from: [parent, child],
            projects: [parentProject, childProject],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].key, parentProject.path)
        XCTAssertEqual(sections[0].items.map(\.id), [parent.id, child.id])
    }

    func testConflictingSiblingProjectsStayInOneHierarchyBlock() {
        let projectA = Project(name: "Alpha", path: "/work/alpha", git: true)
        let projectB = Project(name: "Beta", path: "/work/beta", git: true)
        let parent = SessionListItem(
            session: session(id: "parent", projectPath: nil, parentID: nil),
            child: false
        )
        let childA = SessionListItem(
            session: session(id: "a-child", projectPath: projectA.path, parentID: parent.id),
            child: true
        )
        let childB = SessionListItem(
            session: session(id: "b-child", projectPath: projectB.path, parentID: parent.id),
            child: true
        )

        let sections = SessionGrouping.displaySections(
            from: [parent, childB, childA],
            projects: [projectA, projectB],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].key, projectA.path)
        XCTAssertEqual(Set(sections[0].items.map(\.id)), Set([parent.id, childA.id, childB.id]))
        XCTAssertTrue(sections[0].items.filter { $0.id != parent.id }.allSatisfy(\.child))
    }

    func testSiblingsStayTogetherWhenParentIsFilteredOut() {
        let projectA = Project(name: "Alpha", path: "/work/alpha", git: true)
        let projectB = Project(name: "Beta", path: "/work/beta", git: true)
        let childA = SessionListItem(
            session: session(id: "a-child", projectPath: projectA.path, parentID: "filtered-parent"),
            child: true
        )
        let childB = SessionListItem(
            session: session(id: "b-child", projectPath: projectB.path, parentID: "filtered-parent"),
            child: true
        )

        let sections = SessionGrouping.displaySections(
            from: [childB, childA],
            projects: [projectA, projectB],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].key, projectA.path)
        XCTAssertEqual(Set(sections[0].items.map(\.id)), Set([childA.id, childB.id]))
        XCTAssertFalse(sections[0].items.contains(where: \.child))
    }

    func testChildrenFollowTheirParentNewestFirstWhateverTheServerOrder() {
        let sessions = [
            session(id: "old-root", minute: 5),
            session(id: "parent", minute: 10),
            session(id: "late-child", parentID: "parent", minute: 50),
            session(id: "early-child", parentID: "parent", minute: 20),
            session(id: "middle-root", minute: 40),
        ]
        let expected = [
            Row("parent", child: false),
            Row("late-child", child: true),
            Row("early-child", child: true),
            Row("middle-root", child: false),
            Row("old-root", child: false),
        ]

        XCTAssertEqual(rows(SessionGrouping.groupForDisplay(sessions)), expected)
        XCTAssertEqual(rows(SessionGrouping.groupForDisplay(sessions.reversed())), expected)
    }

    func testGrandchildrenNestInsideTheirOwnParentsBlock() {
        let sessions = [
            session(id: "root", minute: 1),
            session(id: "first", parentID: "root", minute: 5),
            session(id: "grandchild", parentID: "first", minute: 6),
            session(id: "second", parentID: "root", minute: 7),
            session(id: "other", minute: 3),
        ]

        let items = SessionGrouping.groupForDisplay(sessions)

        XCTAssertEqual(rows(items), [
            Row("root", child: false),
            Row("second", child: true),
            Row("first", child: true),
            Row("grandchild", child: true),
            Row("other", child: false),
        ])
        assertChildrenSitInTheirParentsBlock(items)
    }

    func testOrphanIsARootPlacedByItsOwnTime() {
        let sessions = [
            session(id: "newest", minute: 40),
            session(id: "orphan", parentID: "archived-parent", minute: 25),
            session(id: "newer", minute: 30),
            session(id: "oldest", minute: 10),
        ]

        let items = SessionGrouping.groupForDisplay(sessions)

        XCTAssertEqual(rows(items), [
            Row("newest", child: false),
            Row("newer", child: false),
            Row("orphan", child: false),
            Row("oldest", child: false),
        ])
    }

    func testPinnedParentKeepsItsChildrenUnderItInPinned() {
        let project = Project(name: "Alpha", path: "/work/alpha", git: true)
        let sessions = [
            session(id: "pinned-parent", projectPath: project.path, minute: 10, pinned: true),
            session(id: "busy-child", projectPath: project.path, parentID: "pinned-parent", minute: 50),
            session(id: "quiet-child", projectPath: project.path, parentID: "pinned-parent", minute: 20),
            session(id: "project-root", projectPath: project.path, minute: 40),
            session(id: "recent-root", minute: 30),
        ]

        let sections = SessionGrouping.displaySections(
            from: SessionGrouping.groupForDisplay(sessions),
            projects: [project],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.map(\.kind), [.pinned, .project, .ungrouped])
        XCTAssertEqual(rows(sections[0].items), [
            Row("pinned-parent", child: false),
            Row("busy-child", child: true),
            Row("quiet-child", child: true),
        ])
        XCTAssertEqual(rows(sections[1].items), [Row("project-root", child: false)])
        XCTAssertEqual(rows(sections[2].items), [Row("recent-root", child: false)])
    }

    func testPinnedChildLeavesItsParentsBlockAsARoot() {
        let project = Project(name: "Alpha", path: "/work/alpha", git: true)
        let sessions = [
            session(id: "parent", projectPath: project.path, minute: 10),
            session(id: "pinned-child", parentID: "parent", minute: 30, pinned: true),
            session(id: "pinned-grandchild", parentID: "pinned-child", minute: 15),
            session(id: "kept-child", parentID: "parent", minute: 20),
        ]

        let sections = SessionGrouping.displaySections(
            from: SessionGrouping.groupForDisplay(sessions),
            projects: [project],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.map(\.kind), [.pinned, .project])
        XCTAssertEqual(rows(sections[0].items), [
            Row("pinned-child", child: false),
            Row("pinned-grandchild", child: true),
        ])
        XCTAssertEqual(rows(sections[1].items), [
            Row("parent", child: false),
            Row("kept-child", child: true),
        ])
    }

    func testLoopsDuplicatesAndSelfParentsListEachThreadOnce() {
        let sessions = [
            session(id: "b", parentID: "a", minute: 20),
            session(id: "a", parentID: "b", minute: 10),
            session(id: "c", parentID: "a", minute: 30),
            session(id: "self", parentID: "self", minute: 5),
            session(id: "dup", minute: 1),
            session(id: "dup", parentID: "a", minute: 99),
        ]

        let items = SessionGrouping.groupForDisplay(sessions)

        XCTAssertEqual(rows(items), [
            Row("a", child: false),
            Row("c", child: true),
            Row("b", child: true),
            Row("self", child: false),
            Row("dup", child: false),
        ])
    }

    func testCloudFamilyJoinsItsParentsSpace() {
        let engineering = CloudSpace(id: "spc_eng", name: "Engineering", visibility: "team")
        let design = CloudSpace(id: "spc_design", name: "Design", visibility: "team")
        let sessions = [
            session(id: "parent", minute: 10, spaceID: engineering.id),
            session(id: "personal-child", parentID: "parent", minute: 30),
            session(id: "design-child", parentID: "parent", minute: 20, spaceID: design.id),
            session(id: "design-root", minute: 5, spaceID: design.id),
        ]

        let sections = SessionGrouping.displaySections(
            from: SessionGrouping.groupForDisplay(sessions),
            projects: [],
            spaces: [design, engineering],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.map(\.key), [design.id, engineering.id])
        XCTAssertEqual(rows(sections[0].items), [Row("design-root", child: false)])
        XCTAssertEqual(rows(sections[1].items), [
            Row("parent", child: false),
            Row("personal-child", child: true),
            Row("design-child", child: true),
        ])
    }

    func testCollapsedProjectShowsTheFirstRowsOfItsFamilies() {
        let project = Project(name: "Alpha", path: "/work/alpha", git: true)
        var sessions = [session(id: "parent", projectPath: project.path, minute: 1)]
        for index in 0..<6 {
            sessions.append(session(id: "child-\(index)", parentID: "parent", minute: 10 + index))
        }

        let sections = SessionGrouping.displaySections(
            from: SessionGrouping.groupForDisplay(sessions),
            projects: [project],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].total, 7)
        XCTAssertEqual(rows(sections[0].items), [
            Row("parent", child: false),
            Row("child-5", child: true),
            Row("child-4", child: true),
            Row("child-3", child: true),
            Row("child-2", child: true),
        ])
    }

    /// Every list a thread can show in, built from many shapes of family.
    func testEveryListKeepsChildrenInTheirParentsBlock() {
        let projects = [
            Project(name: "Alpha", path: "/work/alpha", git: true),
            Project(name: "Beta", path: "/work/beta", git: true),
        ]
        let spaces = [
            CloudSpace(id: "spc_a", name: "A", visibility: "team"),
            CloudSpace(id: "spc_b", name: "B", visibility: "team"),
        ]
        let sessions = generatedSessions(count: 80)
        let items = SessionGrouping.groupForDisplay(sessions)

        XCTAssertEqual(items.map(\.id).sorted(), sessions.map(\.id).sorted())
        assertChildrenSitInTheirParentsBlock(items)
        var shuffled = SeededGenerator(seed: 7)
        XCTAssertEqual(
            rows(SessionGrouping.groupForDisplay(sessions.shuffled(using: &shuffled))),
            rows(items)
        )

        let groupings: [([Project], [CloudSpace])] = [(projects, []), ([], spaces)]
        for (projectList, spaceList) in groupings {
            let keys = Set(projectList.map(\.path) + spaceList.map(\.id))
            let sections = SessionGrouping.displaySections(
                from: items,
                projects: projectList,
                spaces: spaceList,
                expandedProjectKeys: keys
            )
            XCTAssertEqual(sections.map(\.total).reduce(0, +), sessions.count)
            for section in sections {
                assertChildrenSitInTheirParentsBlock(section.items)
            }
        }
    }

    // MARK: - Helpers

    private struct Row: Equatable, CustomStringConvertible {
        var id: String
        var child: Bool

        init(_ id: String, child: Bool) {
            self.id = id
            self.child = child
        }

        var description: String { child ? "  ↳ \(id)" : id }
    }

    private func rows(_ items: [SessionListItem]) -> [Row] {
        items.map { Row($0.id, child: $0.child) }
    }

    /// A child row's parent is above it with only the parent's descendants in
    /// between, and a row whose parent is in the list is always a child.
    private func assertChildrenSitInTheirParentsBlock(
        _ items: [SessionListItem],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let parentByID = Dictionary(
            items.map { ($0.id, $0.session.parentID) },
            uniquingKeysWith: { first, _ in first }
        )
        func descends(_ id: String, from ancestor: String) -> Bool {
            var current = parentByID[id] ?? nil
            var steps = 0
            while let parentID = current, steps < items.count {
                if parentID == ancestor { return true }
                current = parentByID[parentID] ?? nil
                steps += 1
            }
            return false
        }

        for (index, item) in items.enumerated() {
            let parentIndex = item.session.parentID.flatMap { parentID in
                items.firstIndex { $0.id == parentID }
            }
            guard item.child else {
                XCTAssertNil(parentIndex, "\(item.id) lost its arrow under a listed parent", file: file, line: line)
                continue
            }
            guard let parentIndex, let parentID = item.session.parentID else {
                XCTFail("\(item.id) shows an arrow without its parent in the list", file: file, line: line)
                continue
            }
            XCTAssertLessThan(parentIndex, index, "\(item.id) sits above its parent", file: file, line: line)
            for between in items[min(parentIndex + 1, index)..<index] {
                XCTAssertTrue(
                    between.child && descends(between.id, from: parentID),
                    "\(between.id) separates \(item.id) from its parent \(parentID)",
                    file: file,
                    line: line
                )
            }
        }
    }

    /// Roots, children, grandchildren, orphans, pinned threads and mixed
    /// projects and spaces, from a fixed seed.
    private func generatedSessions(count: Int) -> [JazSession] {
        var generator = SeededGenerator(seed: 42)
        let projectPaths: [String?] = ["/work/alpha", "/work/beta", "/work/other", nil]
        let spaceIDs: [String?] = ["spc_a", "spc_b", nil]
        var sessions: [JazSession] = []
        for index in 0..<count {
            let roll = Int.random(in: 0..<10, using: &generator)
            let parentID: String? = switch roll {
            case 0..<4 where index > 0:
                "s\(Int.random(in: 0..<index, using: &generator))"
            case 4:
                "missing-\(Int.random(in: 0..<3, using: &generator))"
            default:
                nil
            }
            sessions.append(session(
                id: "s\(index)",
                projectPath: projectPaths.randomElement(using: &generator) ?? nil,
                parentID: parentID,
                minute: Int.random(in: 0..<500, using: &generator),
                pinned: Int.random(in: 0..<8, using: &generator) == 0,
                spaceID: spaceIDs.randomElement(using: &generator) ?? nil
            ))
        }
        return sessions
    }

    private func session(
        id: String,
        projectPath: String? = nil,
        parentID: String? = nil,
        minute: Int = 0,
        pinned: Bool = false,
        spaceID: String? = nil
    ) -> JazSession {
        let base = Date(timeIntervalSince1970: 1_784_000_000)
        let time = ISODate.format(base.addingTimeInterval(TimeInterval(minute * 60)))
        return JazSession(
            id: id,
            slug: id,
            title: id.capitalized,
            parentID: parentID,
            status: "idle",
            error: nil,
            archived: false,
            pinned: pinned,
            unread: false,
            runtime: "acp",
            runtimeRef: RuntimeRef(
                type: "acp",
                agent: "codex",
                sessionID: id,
                cwd: nil,
                projectPath: projectPath
            ),
            modelProvider: nil,
            model: nil,
            reasoningEffort: nil,
            usage: nil,
            queuedMessages: nil,
            createdAt: time,
            updatedAt: time,
            lastAttentionAt: time,
            spaceID: spaceID
        )
    }
}

/// SplitMix64, so generated fixtures are the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
