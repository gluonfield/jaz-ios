import SwiftUI

/// Shared context-menu items and confirmation modifier for canonical Projects,
/// used identically by `ThreadListView` and `ProjectsListView`.
struct ProjectContextMenuItems: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject
    var onEdit: (JazProject) -> Void
    var onRequestDelete: (JazProject) -> Void

    var body: some View {
        if !project.isLegacyFolder {
            Button {
                navigation.showProject(project.id)
            } label: {
                Label("Open project", systemImage: "folder")
            }

            if connection.canWriteWorkspace && project.canContribute && !project.archived {
                Button {
                    navigation.showNewChat(spaceID: project.id)
                } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                }
            }

            if projectStore.canManage(project) {
                Button {
                    onEdit(project)
                } label: {
                    Label("Edit project", systemImage: "pencil")
                }

                if !project.archived {
                    Button {
                        Task { await toggleStar() }
                    } label: {
                        Label(
                            project.starred ? "Unstar" : "Star",
                            systemImage: project.starred ? "star.slash" : "star"
                        )
                    }
                }

                Button {
                    Task { await toggleArchived() }
                } label: {
                    Label(
                        project.archived ? "Unarchive" : "Archive",
                        systemImage: project.archived ? "tray.and.arrow.up" : "archivebox"
                    )
                }

                Divider()

                Button(role: .destructive) {
                    onRequestDelete(project)
                } label: {
                    Label("Delete project", systemImage: "trash")
                }
            }
        }
    }

    private func toggleStar() async {
        do {
            let updated = try await projectStore.toggleStar(id: project.id)
            toastStore.show(updated.starred ? "Starred \(updated.name)" : "Unstarred \(updated.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func toggleArchived() async {
        let nextArchived = !project.archived
        do {
            let updated = try await projectStore.setArchived(id: project.id, archived: nextArchived)
            toastStore.show(nextArchived ? "Archived \(updated.name)" : "Unarchived \(updated.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }
}

private struct ProjectDeleteConfirmationModifier: ViewModifier {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore

    @Binding var project: JazProject?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \(project?.name ?? "project")?",
            isPresented: Binding(
                get: { project != nil },
                set: { if !$0 { project = nil } }
            ),
            titleVisibility: .visible,
            presenting: project
        ) { target in
            Button("Delete Project", role: .destructive) {
                Task { await performDelete(target) }
            }
            Button("Cancel", role: .cancel) {
                project = nil
            }
        } message: { target in
            Text("This permanently deletes \(target.name), its instructions, memory, and files. Chats stay unfiled.")
        }
    }

    private func performDelete(_ target: JazProject) async {
        do {
            try await projectStore.deleteProject(id: target.id)
            project = nil
            if navigation.route == .project(target.id) {
                navigation.route = navigation.path.first == .projects ? .projects : nil
            }
            toastStore.show("Deleted \(target.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }
}

extension View {
    func projectDeleteConfirmation(project: Binding<JazProject?>) -> some View {
        modifier(ProjectDeleteConfirmationModifier(project: project))
    }
}
