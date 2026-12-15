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

    private(set) var environments: [CloudEnvironment] = []
    private(set) var machines: [CloudMachine] = []
    private(set) var githubReposResult: CloudGitHubReposResult = .empty
    private var executionRequest: UUID?
    var isLoadingExecutionContext: Bool { executionRequest != nil }
    private(set) var hasLoadedExecutionContext = false

    var githubRepos: [CloudGitHubRepo] { githubReposResult.repos }
    var onlineMachines: [CloudMachine] { machines.filter(\.online) }

    init(connection: ConnectionStore, projectStore: ProjectStore? = nil) {
        self.connection = connection
        self.projectStore = projectStore
    }

    func reset() {
        standaloneSpaces = []
        standaloneLoading = false
        standaloneError = nil
        selectedSpaceFilter = .all
        environments = []
        machines = []
        githubReposResult = .empty
        executionRequest = nil
        hasLoadedExecutionContext = false
    }

    func refreshExecutionContext(force: Bool = false) async {
        guard connection.isCloud, let repo = connection.cloudRepository else { return }
        guard force || !hasLoadedExecutionContext else { return }
        guard !isLoadingExecutionContext else { return }
        let request = UUID()
        executionRequest = request

        let shouldLoadEnvs = connection.supportsCloudEnvironments || connection.capabilities == nil
        let shouldLoadMachines = connection.supportsConnectedMachines
        let shouldLoadGitHub = connection.supportsGitHubRepos

        async let loadedEnvs: [CloudEnvironment]? = shouldLoadEnvs ? (try? await repo.listEnvironments(spaceID: nil)) : nil
        async let loadedMachines: [CloudMachine]? = shouldLoadMachines ? (try? await repo.listMachines()) : nil
        async let loadedGitHub: CloudGitHubReposResult? = shouldLoadGitHub ? (try? await repo.listGitHubRepos(query: nil, includePersonal: true)) : nil

        let (envs, loadedMachineList, ghResult) = await (loadedEnvs, loadedMachines, loadedGitHub)
        guard executionRequest == request else { return }
        executionRequest = nil
        guard connection.cloudRepository === repo else { return }

        var anyRequested = false
        var anySucceeded = false
        if let envs {
            environments = envs
            anySucceeded = true
        }
        if shouldLoadEnvs { anyRequested = true }

        if let loadedMachineList {
            machines = loadedMachineList.sorted { lhs, rhs in
                if lhs.online != rhs.online {
                    return lhs.online && !rhs.online
                }
                return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
            }
            anySucceeded = true
        }
        if shouldLoadMachines { anyRequested = true }

        if let ghResult {
            githubReposResult = ghResult
            anySucceeded = true
        }
        if shouldLoadGitHub { anyRequested = true }

        if !anyRequested || anySucceeded {
            hasLoadedExecutionContext = true
        }
    }

    func compatibleEnvironments(for visibility: ProjectVisibility, projectID: String?) -> [CloudEnvironment] {
        environments.filter { env in
            !env.isDefault
                && env.isStartable
                && env.fits(projectVisibility: visibility, projectID: projectID)
        }
    }

    func environment(for id: String?) -> CloudEnvironment? {
        guard let trimmed = id?.trimmed, !trimmed.isEmpty else { return nil }
        return environments.first { $0.id == trimmed }
    }

    func machine(for deviceID: String?) -> CloudMachine? {
        guard let trimmed = deviceID?.trimmed, !trimmed.isEmpty else { return nil }
        return machines.first { $0.deviceID == trimmed }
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
