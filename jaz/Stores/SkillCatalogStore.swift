import Foundation
import Observation

@MainActor
@Observable
final class SkillCatalogStore {
    private let connection: ConnectionStore

    private(set) var skills: [SkillInfo] = []
    private(set) var markdownSkillSignature = ""
    private(set) var markdownLinkSkills: [SkillInfo] = []
    private(set) var isLoading = false
    private(set) var error: String?

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        skills = []
        refreshDerivedSkillData()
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
            refreshDerivedSkillData()
        } catch {
            if skills.isEmpty {
                skills = []
                refreshDerivedSkillData()
            }
            self.error = nil
        }
    }

    private func refreshDerivedSkillData() {
        markdownSkillSignature = skills
            .map { "\($0.name)\u{1F}\($0.path)" }
            .joined(separator: "\u{1E}")
        markdownLinkSkills = skills.sorted {
            if $0.name.count != $1.name.count {
                return $0.name.count > $1.name.count
            }
            return $0.name < $1.name
        }
    }
}
