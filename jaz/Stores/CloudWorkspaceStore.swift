import Foundation
import Observation

enum CloudSpaceFilter: Hashable, Sendable {
    case all
    case personal
    case space(String)

    var spaceID: String? {
        if case let .space(id) = self {
            return id
        }
        return nil
    }
}

@MainActor
@Observable
final class CloudWorkspaceStore {
    private let connection: ConnectionStore
    private weak var projectStore: ProjectStore?

    private var standaloneSpaces: [CloudSpace] = []
    private var standaloneLoading = false

    var spaces: [CloudSpace] {
        projectStore?.projects ?? standaloneSpaces
    }

    var isLoadingSpaces: Bool {
        projectStore?.isLoading ?? standaloneLoading
    }

    var spacesError: String? {
        get { projectStore?.error ?? standaloneError }
        set {
            if let projectStore {
                projectStore.error = newValue
            } else {
                standaloneError = newValue
            }
        }
    }
    private var standaloneError: String?
    var selectedSpaceFilter: CloudSpaceFilter = .all

    init(connection: ConnectionStore, projectStore: ProjectStore? = nil) {
        self.connection = connection
        self.projectStore = projectStore
    }

    func reset() {
        standaloneSpaces = []
        standaloneLoading = false
        standaloneError = nil
        selectedSpaceFilter = .all
    }

    func refreshSpaces() async {
        if let projectStore {
            await projectStore.refresh()
            if case let .space(id) = selectedSpaceFilter,
               !projectStore.projects.contains(where: { $0.id == id }) {
                selectedSpaceFilter = .all
            }
            return
        }
        guard connection.supportsSpaces, let repo = connection.cloudRepository else { return }
        guard !standaloneLoading else { return }
        standaloneLoading = true
        standaloneError = nil
        defer { standaloneLoading = false }
        do {
            let loaded = try await repo.listSpaces()
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            standaloneSpaces = JazProject.sorted(loaded)
            if case let .space(id) = selectedSpaceFilter,
               !standaloneSpaces.contains(where: { $0.id == id }) {
                selectedSpaceFilter = .all
            }
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            standaloneError = error.localizedDescription
        }
    }

    @discardableResult
    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        if let projectStore {
            return try await projectStore.createProject(ProjectCreateRequest(name: name, visibility: visibility))
        }
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let trimmed = name.trimmed
        let created = try await repo.createSpace(name: trimmed, visibility: visibility)
        if !standaloneSpaces.contains(where: { $0.id == created.id }) {
            standaloneSpaces.append(created)
            standaloneSpaces = JazProject.sorted(standaloneSpaces)
        }
        return created
    }

    func spaceName(for id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return spaces.first { $0.id == id }?.name
    }

    func filteredItems(_ items: [SessionListItem]) -> [SessionListItem] {
        switch selectedSpaceFilter {
        case .all:
            items
        case .personal:
            items.filter { $0.session.spaceID?.trimmed.isEmpty ?? true }
        case let .space(spaceID):
            items.filter { $0.session.spaceID == spaceID }
        }
    }
}
