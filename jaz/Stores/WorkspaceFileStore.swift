import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceFileStore {
    private let connection: ConnectionStore

    private(set) var indexes: [String: WorkspaceFileIndex] = [:]
    private(set) var loadingRoots: Set<String> = []
    private(set) var errors: [String: String] = [:]

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        indexes = [:]
        loadingRoots = []
        errors = [:]
    }

    func load(root: String, force: Bool = false) async {
        let key = root.trimmed
        guard force || indexes[key] == nil else { return }
        guard let repository = connection.repository else {
            errors[key] = APIError.missingRepository.localizedDescription
            return
        }

        loadingRoots.insert(key)
        defer { loadingRoots.remove(key) }
        errors[key] = nil

        do {
            indexes[key] = try await repository.workspaceFiles(path: key)
        } catch {
            if indexes[key] == nil {
                indexes[key] = WorkspaceFileIndex(root: "", entries: [], truncated: false)
            }
            errors[key] = error.localizedDescription
        }
    }
}
