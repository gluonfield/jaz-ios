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

    private(set) var spaces: [CloudSpace] = []
    private(set) var isLoadingSpaces = false

    var spacesError: String?
    var selectedSpaceFilter: CloudSpaceFilter = .all

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        spaces = []
        isLoadingSpaces = false
        spacesError = nil
        selectedSpaceFilter = .all
    }

    func refreshSpaces() async {
        guard connection.supportsSpaces, let repo = connection.cloudRepository else { return }
        guard !isLoadingSpaces else { return }
        isLoadingSpaces = true
        spacesError = nil
        defer { isLoadingSpaces = false }
        do {
            let loaded = try await repo.listSpaces()
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            spaces = loaded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if case let .space(id) = selectedSpaceFilter,
               !spaces.contains(where: { $0.id == id }) {
                selectedSpaceFilter = .all
            }
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            spacesError = error.localizedDescription
        }
    }

    @discardableResult
    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let trimmed = name.trimmed
        let created = try await repo.createSpace(name: trimmed, visibility: visibility)
        if !spaces.contains(where: { $0.id == created.id }) {
            spaces.append(created)
            spaces.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
