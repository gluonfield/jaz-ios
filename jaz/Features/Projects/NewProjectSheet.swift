import SwiftUI

/// Creates a project on Local or Cloud. A project that exists is edited on its own page.
struct NewProjectSheet: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(BotStore.self) private var botStore
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.dismiss) private var dismiss

    var onCreated: (JazProject) -> Void

    @State private var name = ""
    @State private var description = ""
    @State private var coordinatorBotID = ""
    @State private var defaultModel = ""
    @State private var defaultEnvironmentID = ""
    @State private var defaultGitRepos: [ProjectGitRepo] = []
    @State private var environmentClearedNotice: String?
    @State private var repoPickerPresented = false
    @State private var visibility: ProjectVisibility = .private
    @State private var selectedMemberIDs: Set<String> = []
    @State private var saving = false
    @State private var error: String?

    private var defaultReposSummary: String {
        if defaultGitRepos.isEmpty {
            return "None"
        }
        if defaultGitRepos.count == 1 {
            return defaultGitRepos[0].repo
        }
        return "\(defaultGitRepos.count) repositories"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Project") {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section {
                    Picker("Default model", selection: $defaultModel) {
                        Text("None").tag("")
                        ForEach(sessionStore.agentSettings?.projectDefaultModels(keeping: "") ?? [], id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                    }
                    Picker("Coordinator bot", selection: $coordinatorBotID) {
                        Text("None").tag("")
                        ForEach(botStore.coordinatorCandidates) { bot in
                            Text(bot.name).tag(bot.id)
                        }
                    }
                    if connection.isCloud {
                        cloudDefaultsControls
                    }
                } header: {
                    Text("Defaults")
                } footer: {
                    Text("Default model is preselected for new chats. The coordinator bot orchestrates project tasks and updates the status canvas.")
                }

                if connection.isCloud {
                    cloudAccessSection
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Create") {
                        Task { await create() }
                    }
                    .disabled(saving || name.trimmed.isEmpty)
                }
            }
            .loadsProjectSettingOptions()
            .task {
                await projectStore.loadOrgMembers()
            }
            .onChange(of: visibility) { _, nextVisibility in
                guard let env = cloudWorkspace.environment(for: defaultEnvironmentID) else { return }
                if !env.fits(projectVisibility: nextVisibility, projectID: nil) {
                    defaultEnvironmentID = ""
                    environmentClearedNotice = "Cleared \(env.name) because it isn't compatible with \(nextVisibility.label) access."
                }
            }
            .onChange(of: defaultEnvironmentID) { _, next in
                if !next.isEmpty {
                    environmentClearedNotice = nil
                }
            }
            .sheet(isPresented: $repoPickerPresented) {
                GitHubRepoPickerSheet(
                    title: "Default Repositories",
                    selectedRepos: $defaultGitRepos
                )
            }
        }
    }

    @ViewBuilder
    private var cloudDefaultsControls: some View {
        Picker("Default environment", selection: $defaultEnvironmentID) {
            Text(CloudEnvironment.defaultName).tag("")
            ForEach(cloudWorkspace.compatibleEnvironments(for: visibility, projectID: nil)) { env in
                Text(env.name).tag(env.id)
            }
        }
        if let environmentClearedNotice {
            Text(environmentClearedNotice)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.warning)
        }
        Button {
            repoPickerPresented = true
        } label: {
            HStack {
                Text("Default repositories")
                    .foregroundStyle(JazTheme.ink)
                Spacer()
                Text(defaultReposSummary)
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
            }
        }
    }

    @ViewBuilder
    private var cloudAccessSection: some View {
        Section("Who has access") {
            ForEach(ProjectVisibility.allCases) { option in
                Button {
                    visibility = option
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: option.systemImage)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(visibility == option ? JazTheme.ink : JazTheme.ink3)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .font(JazFont.ui(15, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                            Text(option.description(workspaceName: connection.workspaceDisplayName))
                                .font(JazFont.ui(12))
                                .foregroundStyle(JazTheme.ink3)
                        }
                        Spacer(minLength: 8)
                        if visibility == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(JazTheme.primary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if visibility == .selected {
                ProjectMemberChoices(creatorID: connection.cloudProfile?.userID, selected: selectedMemberIDs) { id in
                    selectedMemberIDs.formSymmetricDifference([id])
                }
            }
        }
    }

    private func create() async {
        let trimmedName = name.trimmed
        guard !trimmedName.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let created = try await projectStore.createProject(ProjectCreateRequest(
                name: trimmedName,
                description: description.trimmed,
                coordinatorBotID: coordinatorBotID.nilIfEmpty,
                defaultModel: defaultModel.nilIfEmpty,
                visibility: connection.isCloud ? visibility.rawValue : nil,
                memberUserIDs: connection.isCloud && visibility == .selected
                    ? Array(selectedMemberIDs).sorted()
                    : nil,
                defaultEnvironmentID: connection.isCloud ? defaultEnvironmentID.nilIfEmpty : nil,
                repos: connection.isCloud && !defaultGitRepos.isEmpty ? defaultGitRepos : nil,
                defaultGitRepos: connection.isCloud && !defaultGitRepos.isEmpty ? defaultGitRepos : nil
            ))
            toastStore.show("Created \(created.name)")
            onCreated(created)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
