import SwiftUI

/// Who a Specific-people project is shared with. Each choice saves alone, and
/// only once the project's current people have been read from the server, so
/// a choice never replaces people this sheet has not seen.
struct ProjectPeopleSheet: View {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.dismiss) private var dismiss

    let project: JazProject

    @State private var members: [ProjectMember]?
    @State private var saving = false

    private var canEdit: Bool {
        projectStore.canManage(project)
    }

    var body: some View {
        NavigationStack {
            List {
                if let members {
                    if canEdit {
                        ProjectMemberChoices(
                            creatorID: project.createdBy,
                            selected: Set(members.map(\.userID)),
                            existing: members.filter { $0.userID != project.createdBy }
                        ) { id in
                            Task { await toggle(id, in: members) }
                        }
                        .disabled(saving)
                    } else {
                        ForEach(members) { member in
                            LabeledContent(member.label, value: ProjectRole(raw: member.role).displayLabel)
                        }
                    }
                } else if let error = projectStore.detailErrors[project.id] {
                    Text(error)
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.danger)
                    Button("Retry") {
                        Task { await load() }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                async let people: Void = load()
                if canEdit {
                    await projectStore.loadOrgMembers()
                }
                await people
            }
        }
    }

    private func load() async {
        let loaded = await projectStore.loadProject(id: project.id)
        if projectStore.detailErrors[project.id] == nil {
            members = loaded?.members ?? []
        }
    }

    private func toggle(_ id: String, in members: [ProjectMember]) async {
        saving = true
        defer { saving = false }
        let ids = Set(members.map(\.userID)).subtracting([project.createdBy ?? ""]).symmetricDifference([id])
        if let saved = await projectStore.saveSetting(ProjectPatchRequest(memberUserIDs: ids.sorted()), of: project.id, reporting: toastStore) {
            self.members = saved.members ?? []
        }
    }
}

/// Workspace members to choose a project's people from.
struct ProjectMemberChoices: View {
    @Environment(ProjectStore.self) private var projectStore

    let creatorID: String?
    let selected: Set<String>
    var existing: [ProjectMember] = []
    var onToggle: (String) -> Void

    var body: some View {
        let candidates = projectStore.orgMembers.filter { $0.id != creatorID }
        if projectStore.isLoadingOrgMembers && candidates.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading workspace members…")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }
        } else if candidates.isEmpty && !existing.isEmpty {
            ForEach(existing) { member in
                Text(member.label)
                    .font(JazFont.ui(14))
                    .foregroundStyle(JazTheme.ink2)
            }
        } else if candidates.isEmpty {
            Text("No additional workspace members available.")
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
        } else {
            ForEach(candidates) { member in
                let isSelected = selected.contains(member.id)
                Button {
                    onToggle(member.id)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.label)
                                .font(JazFont.ui(14, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                            if member.label != member.email && !member.email.isEmpty {
                                Text(member.email)
                                    .font(JazFont.ui(12))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? JazTheme.primary : JazTheme.ink3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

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
