import SwiftUI

/// Native SwiftUI Project create, edit, and read-only details sheet shared by Local and Cloud.
struct ProjectEditorSheet: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(BotStore.self) private var botStore
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.dismiss) private var dismiss

    let project: JazProject?
    var onSaved: ((JazProject) -> Void)?
    var onDeleted: (() -> Void)?

    @State private var name = ""
    @State private var description = ""
    @State private var starred = false
    @State private var archived = false
    @State private var paused = false
    @State private var coordinatorBotID = ""
    @State private var defaultModel = ""
    @State private var defaultEnvironmentID = ""
    @State private var defaultGitRepos: [ProjectGitRepo] = []
    @State private var environmentClearedNotice: String?
    @State private var repoPickerPresented = false
    @State private var visibility: ProjectVisibility = .private
    @State private var selectedMemberIDs: Set<String> = []
    @State private var seededProject: JazProject?
    @State private var didSeedForm = false
    @State private var saving = false
    @State private var deleting = false
    @State private var confirmDelete = false
    @State private var error: String?

    private var resolvedProject: JazProject? {
        guard let project else { return nil }
        return projectStore.project(for: project.id) ?? project
    }

    private var canEdit: Bool {
        guard connection.canWriteWorkspace else { return false }
        guard let resolvedProject else { return true }
        return resolvedProject.canManage
    }

    private var navigationTitle: String {
        guard let resolvedProject else { return "New Project" }
        return canEdit ? "Edit Project" : resolvedProject.name
    }

    private var availableCoordinatorBots: [Bot] {
        botStore.bots.filter { !$0.isGroup }
    }

    private var coordinatorBotLabel: String {
        let trimmed = coordinatorBotID.trimmed
        guard !trimmed.isEmpty else { return "None" }
        if let bot = availableCoordinatorBots.first(where: { $0.id == trimmed }) {
            return bot.name
        }
        if let project, let overview = projectStore.overview(for: project.id), overview.coordinator?.botID == trimmed {
            return overview.coordinator?.name ?? trimmed
        }
        return trimmed
    }

    private var compatibleCloudEnvironments: [CloudEnvironment] {
        cloudWorkspace.compatibleEnvironments(for: visibility, projectID: resolvedProject?.id)
    }

    private var defaultEnvironmentLabel: String {
        let trimmed = defaultEnvironmentID.trimmed
        guard !trimmed.isEmpty else { return CloudEnvironment.defaultName }
        return cloudWorkspace.environment(for: trimmed)?.name ?? trimmed
    }

    private var defaultReposSummary: String {
        if defaultGitRepos.isEmpty {
            return "None"
        }
        if defaultGitRepos.count == 1 {
            return defaultGitRepos[0].repo
        }
        return "\(defaultGitRepos.count) repositories"
    }

    private var availableDefaultModels: [(value: String, label: String)] {
        guard let settings = sessionStore.agentSettings else { return [] }
        var options: [(value: String, label: String)] = []
        var seen: Set<String> = []
        for agentKey in settings.enabledAgents {
            let agentName = settings.agentDisplayName(for: agentKey)
            let models = settings.models(for: agentKey)
            if models.isEmpty {
                let fallback = settings.defaultModel(for: agentKey)
                if !fallback.isEmpty {
                    let wire = "\(agentKey)/\(fallback)"
                    if seen.insert(wire).inserted {
                        options.append((wire, "\(agentName) · \(fallback)"))
                    }
                }
            } else {
                for model in models {
                    let wire = "\(agentKey)/\(model.value)"
                    if seen.insert(wire).inserted {
                        options.append((wire, "\(agentName) · \(model.label)"))
                    }
                }
            }
        }
        let current = defaultModel.trimmed
        if !current.isEmpty, !seen.contains(current) {
            options.insert((current, current), at: 0)
        }
        return options
    }

    var body: some View {
        NavigationStack {
            Form {
                if !canEdit {
                    Section {
                        Label(
                            resolvedProject?.isViewer == true
                                ? "View-only access to this project."
                                : "Only project admins can change project settings.",
                            systemImage: "eye"
                        )
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink3)
                    }
                }

                Section("Project") {
                    if canEdit {
                        TextField("Name", text: $name)
                            .autocorrectionDisabled()
                        TextField("Description", text: $description, axis: .vertical)
                            .lineLimit(2...5)
                    } else {
                        LabeledContent("Name", value: name)
                        if !description.trimmed.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Description")
                                    .font(JazFont.ui(12, weight: .medium))
                                    .foregroundStyle(JazTheme.ink3)
                                Text(description)
                                    .font(JazFont.ui(15))
                                    .foregroundStyle(JazTheme.ink)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                defaultsSection

                if resolvedProject != nil && canEdit {
                    Section("Organization") {
                        Toggle("Starred", isOn: $starred)
                        Toggle("Paused", isOn: $paused)
                        Toggle("Archived", isOn: $archived)
                    }
                } else if resolvedProject != nil && paused {
                    Section("Organization") {
                        LabeledContent("Status", value: "Paused")
                    }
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

                if let resolvedProject, canEdit {
                    Section {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label(deleting ? "Deleting…" : "Delete Project", systemImage: "trash")
                        }
                        .disabled(saving || deleting)
                    } footer: {
                        Text("Deletes \(resolvedProject.name), its instructions, memory, and files. Chats stay unfiled.")
                    }
                }
            }
            .toggleStyle(.systemGreen)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(canEdit ? "Cancel" : "Close") {
                        dismiss()
                    }
                    .disabled(saving || deleting)
                }
                if canEdit {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saving ? "Saving…" : (resolvedProject == nil ? "Create" : "Save")) {
                            Task { await save() }
                        }
                        .disabled(saving || deleting || name.trimmed.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                "Delete Project?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete Project", role: .destructive) {
                    Task { await deleteProject() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes the project, its instructions, memory, and files. Chats move out of the project.")
            }
            .task {
                await loadFormData()
            }
            .onChange(of: visibility) { _, nextVisibility in
                guard connection.isCloud else { return }
                let trimmedEnv = defaultEnvironmentID.trimmed
                guard !trimmedEnv.isEmpty, let env = cloudWorkspace.environment(for: trimmedEnv) else { return }
                if !env.fits(projectVisibility: nextVisibility, projectID: resolvedProject?.id) {
                    defaultEnvironmentID = ""
                    environmentClearedNotice = "Cleared \(env.name) because it isn't compatible with \(nextVisibility.label) access."
                }
            }
            .onChange(of: defaultEnvironmentID) { _, next in
                if !next.trimmed.isEmpty {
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
    private var defaultsSection: some View {
        Section {
            if canEdit {
                Picker("Default model", selection: $defaultModel) {
                    Text("None").tag("")
                    ForEach(availableDefaultModels, id: \.value) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                Picker("Coordinator bot", selection: $coordinatorBotID) {
                    Text("None").tag("")
                    ForEach(availableCoordinatorBots, id: \.id) { bot in
                        Text(bot.name).tag(bot.id)
                    }
                }
                if connection.isCloud {
                    cloudDefaultsControls
                }
            } else {
                LabeledContent(
                    "Default model",
                    value: availableDefaultModels.first { $0.value == defaultModel }?.label
                        ?? (defaultModel.trimmed.isEmpty ? "None" : defaultModel)
                )
                LabeledContent("Coordinator bot", value: coordinatorBotLabel)
                if connection.isCloud {
                    LabeledContent("Default environment", value: defaultEnvironmentLabel)
                    LabeledContent("Default repositories", value: defaultReposSummary)
                }
            }
        } header: {
            Text("Defaults")
        } footer: {
            Text("Default model is preselected for new chats. The coordinator bot orchestrates project tasks and updates the status canvas.")
        }
    }

    @ViewBuilder
    private var cloudDefaultsControls: some View {
        let envs = compatibleCloudEnvironments
        let currentEnv = defaultEnvironmentID.trimmed
        Picker("Default environment", selection: $defaultEnvironmentID) {
            Text(CloudEnvironment.defaultName).tag("")
            ForEach(envs) { env in
                Text(env.name).tag(env.id)
            }
            if !currentEnv.isEmpty, !envs.contains(where: { $0.id == defaultEnvironmentID }) {
                Text(defaultEnvironmentLabel).tag(defaultEnvironmentID)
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
            if canEdit {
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
                    selectedMembersList
                }
            } else {
                LabeledContent("Access", value: visibility.label)
                if visibility == .selected, let members = resolvedProject?.members, !members.isEmpty {
                    ForEach(members) { member in
                        LabeledContent(member.label, value: ProjectRole(raw: member.role).displayLabel)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var selectedMembersList: some View {
        let creatorID = resolvedProject?.createdBy ?? connection.cloudProfile?.userID
        let candidates = projectStore.orgMembers.filter { $0.id != creatorID }
        if projectStore.isLoadingOrgMembers && candidates.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading workspace members…")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }
        } else if candidates.isEmpty {
            if let members = resolvedProject?.members?.filter({ $0.userID != creatorID }), !members.isEmpty {
                ForEach(members) { member in
                    Text(member.label)
                        .font(JazFont.ui(14))
                        .foregroundStyle(JazTheme.ink2)
                }
            } else {
                Text("No additional workspace members available.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }
        } else {
            ForEach(candidates) { member in
                let isSelected = selectedMemberIDs.contains(member.id)
                Button {
                    if isSelected {
                        selectedMemberIDs.remove(member.id)
                    } else {
                        selectedMemberIDs.insert(member.id)
                    }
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

    private func loadFormData() async {
        if !didSeedForm {
            seed(from: resolvedProject)
            didSeedForm = true
        }
        if sessionStore.agentSettings == nil {
            await sessionStore.loadMetadata()
        }
        if botStore.bots.isEmpty {
            await botStore.refresh()
        }
        if let project {
            if let fresh = await projectStore.loadProject(id: project.id) {
                mergeFresh(fresh)
            }
        }
        if connection.isCloud {
            async let membersLoad: Void = projectStore.loadOrgMembers()
            async let executionLoad: Void = cloudWorkspace.refreshExecutionContext()
            _ = await (membersLoad, executionLoad)
        }
    }

    private func seed(from record: JazProject?) {
        seededProject = record
        guard let record else {
            visibility = .private
            defaultEnvironmentID = ""
            defaultGitRepos = []
            return
        }
        name = record.name
        description = record.description
        starred = record.starred
        archived = record.archived
        paused = record.paused
        coordinatorBotID = record.coordinatorBotID ?? ""
        defaultModel = record.defaultModel
        defaultEnvironmentID = record.defaultEnvironmentID ?? ""
        defaultGitRepos = record.effectiveRepos
        visibility = record.visibilityKind
        selectedMemberIDs = Self.memberIDs(from: record)
    }

    /// Merges server detail (notably `members` omitted from list responses) without
    /// overwriting any field the user already edited while the detail fetch was in flight.
    private func mergeFresh(_ fresh: JazProject) {
        let baseline = seededProject
        if name == (baseline?.name ?? "") {
            name = fresh.name
        }
        if description == (baseline?.description ?? "") {
            description = fresh.description
        }
        if starred == (baseline?.starred ?? false) {
            starred = fresh.starred
        }
        if archived == (baseline?.archived ?? false) {
            archived = fresh.archived
        }
        if paused == (baseline?.paused ?? false) {
            paused = fresh.paused
        }
        if coordinatorBotID == (baseline?.coordinatorBotID ?? "") {
            coordinatorBotID = fresh.coordinatorBotID ?? ""
        }
        if defaultModel == (baseline?.defaultModel ?? "") {
            defaultModel = fresh.defaultModel
        }
        if defaultEnvironmentID == (baseline?.defaultEnvironmentID ?? "") {
            defaultEnvironmentID = fresh.defaultEnvironmentID ?? ""
        }
        if defaultGitRepos == (baseline?.effectiveRepos ?? []) {
            defaultGitRepos = fresh.effectiveRepos
        }
        if visibility == (baseline?.visibilityKind ?? .private) {
            visibility = fresh.visibilityKind
        }
        let baselineMembers = baseline.map(Self.memberIDs(from:)) ?? []
        if selectedMemberIDs == baselineMembers {
            selectedMemberIDs = Self.memberIDs(from: fresh)
        }
        seededProject = fresh
    }

    private static func memberIDs(from record: JazProject) -> Set<String> {
        let creatorID = record.createdBy
        return Set(
            (record.members ?? [])
                .map(\.userID)
                .filter { !$0.isEmpty && $0 != creatorID }
        )
    }

    private func save() async {
        let trimmedName = name.trimmed
        guard canEdit, !trimmedName.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let saved: JazProject
            if let existing = resolvedProject {
                let baselineEnv = seededProject?.defaultEnvironmentID ?? ""
                let trimmedEnv = defaultEnvironmentID.trimmed
                let envChanged = connection.isCloud && trimmedEnv != baselineEnv
                let baselineRepos = seededProject?.effectiveRepos ?? []
                let reposChanged = connection.isCloud && defaultGitRepos != baselineRepos
                let patch = ProjectPatchRequest(
                    name: trimmedName,
                    description: description.trimmed,
                    starred: starred,
                    archived: archived,
                    paused: paused,
                    coordinatorBotID: coordinatorBotID.trimmed,
                    defaultModel: defaultModel.trimmed,
                    visibility: connection.isCloud ? visibility.rawValue : nil,
                    memberUserIDs: connection.isCloud
                        ? (visibility == .selected ? Array(selectedMemberIDs).sorted() : [])
                        : nil,
                    defaultEnvironmentID: envChanged ? trimmedEnv : nil,
                    repos: reposChanged ? defaultGitRepos : nil,
                    defaultGitRepos: reposChanged ? defaultGitRepos : nil
                )
                saved = try await projectStore.updateProject(id: existing.id, patch: patch)
                if !projectStore.isOverviewUnsupported(for: existing.id) {
                    _ = await projectStore.loadOverview(projectID: existing.id)
                }
                toastStore.show("Updated \(saved.name)")
            } else {
                let request = ProjectCreateRequest(
                    name: trimmedName,
                    description: description.trimmed,
                    coordinatorBotID: coordinatorBotID.trimmed.nilIfEmpty,
                    defaultModel: defaultModel.trimmed.nilIfEmpty,
                    visibility: connection.isCloud ? visibility.rawValue : nil,
                    memberUserIDs: connection.isCloud && visibility == .selected
                        ? Array(selectedMemberIDs).sorted()
                        : nil,
                    defaultEnvironmentID: connection.isCloud ? defaultEnvironmentID.trimmed.nilIfEmpty : nil,
                    repos: connection.isCloud && !defaultGitRepos.isEmpty ? defaultGitRepos : nil,
                    defaultGitRepos: connection.isCloud && !defaultGitRepos.isEmpty ? defaultGitRepos : nil
                )
                saved = try await projectStore.createProject(request)
                toastStore.show("Created \(saved.name)")
            }
            onSaved?(saved)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteProject() async {
        guard let existing = resolvedProject, canEdit, !deleting else { return }
        deleting = true
        error = nil
        defer { deleting = false }
        do {
            try await projectStore.deleteProject(id: existing.id)
            toastStore.show("Deleted \(existing.name)")
            onDeleted?()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
