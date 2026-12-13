import SwiftUI

/// A project's settings as menu rows, shown from its title and from the
/// badges under it. Each choice saves alone, so changing one never resends
/// another, least of all who the project is shared with.
struct ProjectSettingsMenu: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(BotStore.self) private var botStore
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject
    var onShowPeople: () -> Void
    var onShowRepos: () -> Void
    var onRequestDelete: () -> Void

    var body: some View {
        Picker("Default model", selection: setting(project.defaultModel) { ProjectPatchRequest(defaultModel: $0) }) {
            Text("None").tag("")
            ForEach(sessionStore.agentSettings?.projectDefaultModels(keeping: project.defaultModel) ?? [], id: \.value) { option in
                Text(option.label).tag(option.value)
            }
        }
        .pickerStyle(.menu)

        Picker("Coordinator bot", selection: coordinator) {
            Text("None").tag("")
            ForEach(botStore.coordinatorCandidates) { bot in
                Text(bot.name).tag(bot.id)
            }
        }
        .pickerStyle(.menu)

        if connection.isCloud {
            Picker("Who has access", selection: access) {
                ForEach(ProjectVisibility.allCases) { option in
                    Label(option.label, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.menu)

            if project.visibilityKind == .selected {
                Button(action: onShowPeople) {
                    Label("People…", systemImage: "person.2")
                }
            }

            Picker("Default environment", selection: setting(environmentID) { ProjectPatchRequest(defaultEnvironmentID: $0) }) {
                Text(CloudEnvironment.defaultName).tag("")
                ForEach(environments) { env in
                    Text(env.name).tag(env.id)
                }
            }
            .pickerStyle(.menu)

            Button(action: onShowRepos) {
                Label("Repositories…", systemImage: "arrow.triangle.branch")
            }
        }

        Divider()

        Button {
            Task { await setPaused(!project.paused) }
        } label: {
            Label(project.paused ? "Resume" : "Pause", systemImage: project.paused ? "play.circle" : "pause.circle")
        }

        Button {
            Task { await setArchived(!project.archived) }
        } label: {
            Label(
                project.archived ? "Unarchive" : "Archive",
                systemImage: project.archived ? "tray.and.arrow.up" : "archivebox"
            )
        }

        Divider()

        Button(role: .destructive, action: onRequestDelete) {
            Label("Delete Project", systemImage: "trash")
        }
    }

    private var environmentID: String {
        project.defaultEnvironmentID ?? ""
    }

    /// The environments that fit the project's access, plus its current one
    /// while that still exists.
    private var environments: [CloudEnvironment] {
        let fitting = cloudWorkspace.compatibleEnvironments(for: project.visibilityKind, projectID: project.id)
        guard let current = cloudWorkspace.environment(for: environmentID), !fitting.contains(where: { $0.id == current.id }) else { return fitting }
        return fitting + [current]
    }

    private var coordinator: Binding<String> {
        Binding {
            project.coordinatorBotID ?? ""
        } set: { botID in
            Task { await setCoordinator(botID) }
        }
    }

    private var access: Binding<ProjectVisibility> {
        Binding {
            project.visibilityKind
        } set: { next in
            Task { await setAccess(next) }
        }
    }

    private func setting(_ value: String, patch: @escaping (String) -> ProjectPatchRequest) -> Binding<String> {
        Binding {
            value
        } set: { next in
            Task { await projectStore.saveSetting(patch(next), of: project.id, reporting: toastStore) }
        }
    }

    /// An environment that does not fit the new access goes back to Default
    /// in the same save, which the server would otherwise refuse.
    private func setAccess(_ next: ProjectVisibility) async {
        let unfit = cloudWorkspace.environment(for: environmentID).flatMap { env in
            env.fits(projectVisibility: next, projectID: project.id) ? nil : env
        }
        let patch = ProjectPatchRequest(visibility: next.rawValue, defaultEnvironmentID: unfit == nil ? nil : "")
        guard await projectStore.saveSetting(patch, of: project.id, reporting: toastStore) != nil, let unfit else { return }
        toastStore.show("Cleared \(unfit.name) because it isn't compatible with \(next.label) access.")
    }

    private func setCoordinator(_ botID: String) async {
        do {
            _ = try await projectStore.setCoordinatorBot(id: project.id, botID: botID)
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func setPaused(_ paused: Bool) async {
        do {
            let updated = try await projectStore.setPaused(id: project.id, paused: paused)
            toastStore.show(paused ? "Paused \(updated.name)" : "Resumed \(updated.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func setArchived(_ archived: Bool) async {
        do {
            let updated = try await projectStore.setArchived(id: project.id, archived: archived)
            toastStore.show(archived ? "Archived \(updated.name)" : "Unarchived \(updated.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }
}
