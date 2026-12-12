import Observation

@MainActor
@Observable
final class NewChatWorktree {
    nonisolated struct Target: Equatable {
        let repository: any SessionRepository
        /// Legacy folder selection uses nil for the project ID.
        let projectID: String?

        static func == (lhs: Target, rhs: Target) -> Bool {
            lhs.repository === rhs.repository && lhs.projectID == rhs.projectID
        }
    }

    struct Choice {
        let defaultValue: Bool
        var override: Bool? = nil

        var isOn: Bool { override ?? defaultValue }
    }

    private var target: Target?
    private var choice: Choice?

    func choice(for target: Target?) -> Choice? {
        target == self.target ? choice : nil
    }

    func set(_ isOn: Bool, for target: Target) {
        guard target == self.target else { return }
        choice?.override = isOn
    }

    func load(_ target: Target?) async {
        guard !Task.isCancelled else { return }
        if target != self.target { choice = nil }
        self.target = target
        guard let target else { return }
        guard let projectID = target.projectID else {
            choice = choice ?? Choice(defaultValue: false, override: false)
            return
        }

        choice = nil
        // Show the toggle only when the server reports a Git folder default.
        // An unset override leaves the default to the server at creation.
        let folder = try? await target.repository.projectsAPI.startFolder(projectID: projectID)
        guard !Task.isCancelled, target == self.target, let defaultValue = folder?.defaultWorktree else { return }
        choice = Choice(defaultValue: defaultValue)
    }
}
