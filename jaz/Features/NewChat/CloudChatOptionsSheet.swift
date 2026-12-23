import SwiftUI

/// Searchable multi-select sheet for attaching GitHub repositories to a Cloud Project or chat.
struct GitHubRepoPickerSheet: View {
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(\.dismiss) private var dismiss

    let title: String
    @Binding var selectedRepos: [ProjectGitRepo]
    var onSelectionChanged: (() -> Void)? = nil

    @State private var searchText = ""

    private var filteredRepos: [CloudGitHubRepo] {
        let needle = searchText.trimmed.lowercased()
        let active = cloudWorkspace.githubRepos.filter { !$0.archived }
        guard !needle.isEmpty else { return active }
        return active.filter { $0.fullName.lowercased().contains(needle) }
    }

    private func isSelected(_ fullName: String) -> Bool {
        selectedRepos.contains { $0.repo.caseInsensitiveCompare(fullName) == .orderedSame }
    }

    private func toggle(_ repo: CloudGitHubRepo) {
        if let index = selectedRepos.firstIndex(where: { $0.repo.caseInsensitiveCompare(repo.fullName) == .orderedSame }) {
            selectedRepos.remove(at: index)
        } else {
            selectedRepos.append(ProjectGitRepo(repo: repo.fullName, repoID: repo.repoID, baseBranch: repo.defaultBranch.nilIfEmpty, mountDir: nil))
        }
        onSelectionChanged?()
    }

    var body: some View {
        NavigationStack {
            List {
                if !selectedRepos.isEmpty {
                    Section("Selected") {
                        ForEach(selectedRepos) { item in
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(JazTheme.primary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.repo)
                                        .font(JazFont.ui(14, weight: .medium))
                                        .foregroundStyle(JazTheme.ink)
                                    if let branch = item.baseBranch?.trimmed.nilIfEmpty {
                                        Text(branch)
                                            .font(JazFont.mono(12))
                                            .foregroundStyle(JazTheme.ink3)
                                    }
                                }
                                Spacer(minLength: 8)
                                Button("Remove") {
                                    selectedRepos.removeAll { $0.repo.caseInsensitiveCompare(item.repo) == .orderedSame }
                                    onSelectionChanged?()
                                }
                                .font(JazFont.ui(13))
                                .foregroundStyle(JazTheme.danger)
                            }
                        }
                    }
                }

                Section("GitHub Repositories") {
                    if cloudWorkspace.isLoadingExecutionContext && cloudWorkspace.githubRepos.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading repositories…")
                                .font(JazFont.ui(14))
                                .foregroundStyle(JazTheme.ink3)
                        }
                    } else if cloudWorkspace.githubReposResult.connectRequired {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("GitHub not connected", systemImage: "link.badge.plus")
                                .font(JazFont.ui(14, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                            Text(cloudWorkspace.githubReposResult.notice ?? "Connect your GitHub account in Plugins on Jaz Cloud to attach repositories.")
                                .font(JazFont.ui(13))
                                .foregroundStyle(JazTheme.ink3)
                        }
                        .padding(.vertical, 4)
                    } else if filteredRepos.isEmpty {
                        Text(searchText.trimmed.isEmpty ? "No accessible GitHub repositories found." : "No matching repositories.")
                            .font(JazFont.ui(14))
                            .foregroundStyle(JazTheme.ink3)
                    } else {
                        ForEach(filteredRepos) { repo in
                            let selected = isSelected(repo.fullName)
                            Button {
                                toggle(repo)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: repo.isPrivate ? "lock" : "globe")
                                        .font(.system(size: 13))
                                        .foregroundStyle(JazTheme.ink3)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(repo.fullName)
                                            .font(JazFont.ui(14, weight: .medium))
                                            .foregroundStyle(JazTheme.ink)
                                        Text(repo.defaultBranch)
                                            .font(JazFont.mono(12))
                                            .foregroundStyle(JazTheme.ink3)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? JazTheme.primary : JazTheme.ink3)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Filter repositories")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await cloudWorkspace.refreshExecutionContext()
            }
            .refreshable {
                await cloudWorkspace.refreshExecutionContext(force: true)
            }
        }
    }
}

/// Environments and repositories available when starting a Cloud chat.
struct CloudChatOptionsSheet: View {
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(\.dismiss) private var dismiss

    @Bindable var configuration: NewChatConfiguration
    let selectedProject: JazProject?

    @State private var repoPickerPresented = false

    private var compatibleEnvironments: [CloudEnvironment] {
        cloudWorkspace.environments.filter { $0.selectableForThread(in: selectedProject?.id) }
    }

    private var resolvedEnvironment: ResolvedThreadEnvironment {
        ResolvedThreadEnvironment.resolve(
            environments: cloudWorkspace.environments,
            chosenID: configuration.selectedEnvironmentID,
            project: selectedProject
        )
    }

    private var environmentPickerSelection: Binding<String> {
        Binding(
            get: { configuration.selectedEnvironmentID ?? "" },
            set: { value in
                configuration.selectedEnvironmentID = value.trimmed.nilIfEmpty
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                cloudEnvironmentSection
                repositoriesSection
            }
            .navigationTitle("Cloud Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $repoPickerPresented) {
                GitHubRepoPickerSheet(
                    title: "Repositories",
                    selectedRepos: $configuration.selectedGitRepos
                )
            }
            .task {
                await cloudWorkspace.refreshExecutionContext(force: true)
            }
        }
    }

    private var cloudEnvironmentSection: some View {
        Section {
            Picker("Environment", selection: environmentPickerSelection) {
                Text(defaultEnvironmentPickerLabel).tag("")
                if selectedProject?.defaultEnvironmentID?.trimmed.isEmpty == false {
                    Text(CloudEnvironment.defaultName).tag(CloudEnvironment.defaultID)
                }
                ForEach(compatibleEnvironments) { env in
                    Text(env.name).tag(env.id)
                }
            }

            if let env = resolvedEnvironment.environment {
                let summary = env.summaryLine
                if !summary.isEmpty {
                    Text(summary)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
                if let missing = env.missingUserSecrets, !missing.isEmpty {
                    Label(
                        "Missing personal secrets: \(missing.joined(separator: ", "))",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.warning)
                }
            }
        } header: {
            Text("Environment")
        }
    }

    private var defaultEnvironmentPickerLabel: String {
        if let projectEnvID = selectedProject?.defaultEnvironmentID?.trimmed, !projectEnvID.isEmpty,
           let env = cloudWorkspace.environment(for: projectEnvID) {
            return "Project default (\(env.name))"
        }
        return CloudEnvironment.defaultName
    }

    private var repositoriesSection: some View {
        Section {
            if resolvedEnvironment.picksRepos {
                Button {
                    repoPickerPresented = true
                } label: {
                    HStack {
                        Text("GitHub repositories")
                            .foregroundStyle(JazTheme.ink)
                        Spacer()
                        Text(configuration.selectedGitRepos.isEmpty ? "None" : "\(configuration.selectedGitRepos.count)")
                            .foregroundStyle(JazTheme.ink3)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }

                ForEach(configuration.selectedGitRepos) { repo in
                    HStack {
                        Text(repo.repo)
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                        Spacer()
                        if let branch = repo.baseBranch?.trimmed.nilIfEmpty {
                            Text(branch)
                                .font(JazFont.mono(12))
                                .foregroundStyle(JazTheme.ink3)
                        }
                    }
                }
            } else {
                Text("Repositories are pinned by \(resolvedEnvironment.environment?.name ?? "the selected environment").")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }
        } header: {
            Text("Repositories")
        }
    }
}
