import Foundation
import Observation

enum WorkspaceFileSource: Hashable {
    case workspace(String)
    case project(String)
}

@MainActor
@Observable
final class WorkspaceFileStore {
    private let connection: ConnectionStore
    private var loads: [WorkspaceFileSource: Task<Void, Never>] = [:]

    private(set) var indexes: [WorkspaceFileSource: WorkspaceFileIndex] = [:]
    private(set) var errors: [WorkspaceFileSource: String] = [:]

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func isLoading(_ source: WorkspaceFileSource) -> Bool {
        loads[source] != nil
    }

    func reset() {
        for load in loads.values {
            load.cancel()
        }
        loads = [:]
        indexes = [:]
        errors = [:]
    }

    // The workspace owns its index. Closing a picker releases the view, while
    // an in-flight lookup can still satisfy the next opener of the same index.
    func load(_ source: WorkspaceFileSource, force: Bool = false) async {
        if let pending = loads[source] {
            await pending.value
            return
        }
        guard force || indexes[source] == nil else { return }
        guard let repository = connection.repository else {
            errors[source] = APIError.missingRepository.localizedDescription
            return
        }

        errors[source] = nil
        let load = Task {
            defer {
                if !Task.isCancelled { loads[source] = nil }
            }
            do {
                let index: WorkspaceFileIndex
                switch source {
                case .workspace(let path): index = try await repository.workspaceFiles(path: path)
                case .project(let id): index = try await repository.projectsAPI.fileMentionIndex(projectID: id)
                }
                try Task.checkCancellation()
                guard connection.repository === repository else { return }
                indexes[source] = index
            } catch {
                guard !Task.isCancelled, connection.repository === repository else { return }
                errors[source] = error.localizedDescription
            }
        }
        loads[source] = load
        await load.value
    }
}
