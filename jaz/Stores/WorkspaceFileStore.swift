import Foundation
import Observation

enum ComposerFileSource: Hashable {
    case workspace(String)
    case project(String)
}

@MainActor
@Observable
final class WorkspaceFileStore {
    private let connection: ConnectionStore
    private var generation = 0

    private(set) var indexes: [ComposerFileSource: WorkspaceFileIndex] = [:]
    private(set) var loading: Set<ComposerFileSource> = []
    private(set) var errors: [ComposerFileSource: String] = [:]

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        generation += 1
        indexes = [:]
        loading = []
        errors = [:]
    }

    func load(_ source: ComposerFileSource, force: Bool = false) async {
        guard (force || indexes[source] == nil), !loading.contains(source) else { return }
        guard let repository = connection.repository else {
            errors[source] = APIError.missingRepository.localizedDescription
            return
        }

        let requestGeneration = generation
        loading.insert(source)
        defer {
            if generation == requestGeneration { loading.remove(source) }
        }
        errors[source] = nil

        do {
            let index: WorkspaceFileIndex
            switch source {
            case .workspace(let path): index = try await repository.workspaceFiles(path: path)
            case .project(let id): index = try await repository.projectsAPI.fileMentionIndex(projectID: id)
            }
            try Task.checkCancellation()
            guard generation == requestGeneration, connection.repository === repository else { return }
            indexes[source] = index
        } catch {
            guard !Task.isCancelled, generation == requestGeneration, connection.repository === repository else { return }
            errors[source] = error.localizedDescription
        }
    }
}
