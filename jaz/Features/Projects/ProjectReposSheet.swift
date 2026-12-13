import SwiftUI

/// A project's repositories, saved as each one is added or removed.
struct ProjectReposSheet: View {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(ToastStore.self) private var toastStore

    let projectID: String

    @State private var repos: [ProjectGitRepo]
    @State private var saved: [ProjectGitRepo]
    @State private var saving = false

    init(project: JazProject) {
        projectID = project.id
        _repos = State(initialValue: project.effectiveRepos)
        _saved = State(initialValue: project.effectiveRepos)
    }

    var body: some View {
        GitHubRepoPickerSheet(title: "Repositories", selectedRepos: $repos) {
            Task { await save() }
        }
        .disabled(saving)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let patch = ProjectPatchRequest(repos: repos, defaultGitRepos: repos)
        if let project = await projectStore.saveSetting(patch, of: projectID, reporting: toastStore) {
            saved = project.effectiveRepos
        }
        repos = saved
    }
}
