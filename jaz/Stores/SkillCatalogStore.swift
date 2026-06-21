import Foundation
import Observation

@MainActor
@Observable
final class SkillCatalogStore {
    private let connection: ConnectionStore

    private(set) var skills: [SkillInfo] = []
    private(set) var isLoading = false
    private(set) var error: String?

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        skills = []
        isLoading = false
        error = nil
    }

    func load(force: Bool = false) async {
        guard force || skills.isEmpty else { return }
        guard let repository = connection.repository else {
            error = APIError.missingRepository.localizedDescription
            return
        }

        isLoading = true
        defer { isLoading = false }
        error = nil

        do {
            skills = try await repository.skills()
        } catch {
            if skills.isEmpty {
                skills = []
            }
            self.error = nil
        }
    }
}
