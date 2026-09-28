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
    }

    private func session(id: String, projectPath: String?, parentID: String?) -> JazSession {
        JazSession(
            id: id,
            slug: id,
            title: id.capitalized,
            parentID: parentID,
            status: "idle",
            error: nil,
            archived: false,
            pinned: false,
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
            createdAt: "2026-07-18T12:00:00Z",
            updatedAt: "2026-07-18T12:00:00Z",
            lastAttentionAt: "2026-07-18T12:00:00Z"
        )
    }
}
