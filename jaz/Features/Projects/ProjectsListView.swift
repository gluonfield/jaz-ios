import SwiftUI

/// Projects directory listing active and archived projects across Local and Cloud.
struct ProjectsListView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case active = "Active"
        case archived = "Archived"

        var id: String { rawValue }
    }

    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation

    @State private var filter: Filter = .active
    @State private var searchQuery = ""
    @State private var showCreateSheet = false
    @State private var editingProject: JazProject?
    @State private var deletingProject: JazProject?

    private var displayedProjects: [JazProject] {
        let base = filter == .active ? projectStore.projects : projectStore.archivedProjects
        let needle = searchQuery.trimmed.lowercased()
        guard !needle.isEmpty else { return base }
        return base.filter { project in
            project.name.lowercased().contains(needle)
                || project.description.lowercased().contains(needle)
        }
    }

    private var isLoading: Bool {
        filter == .active ? projectStore.isLoading : projectStore.isLoadingArchived
    }

    private var currentError: String? {
        filter == .active ? projectStore.error : projectStore.archivedError
    }

    var body: some View {
        VStack(spacing: 0) {
            if projectStore.supportsCanonicalProjects {
                Picker("Projects", selection: $filter) {
                    ForEach(Filter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            content
        }
        .background(JazTheme.bg.ignoresSafeArea())
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, prompt: "Search projects")
        .toolbar {
            if connection.canWriteWorkspace && projectStore.supportsCanonicalProjects {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New project")
                }
            }
        }
        .task {
            await projectStore.refresh(includeArchived: true)
        }
        .onChange(of: filter) { _, next in
            if next == .archived {
                Task { await projectStore.refreshArchived() }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            ProjectEditorSheet(project: nil) { created in
                navigation.showProject(created.id)
            }
        }
        .sheet(item: $editingProject) { project in
            ProjectEditorSheet(project: project)
        }
        .projectDeleteConfirmation(project: $deletingProject)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && displayedProjects.isEmpty {
            ScrollView {
                SkeletonRows(count: 6)
                    .padding(16)
            }
        } else if let currentError, displayedProjects.isEmpty {
            VStack(spacing: 12) {
                ErrorNotice(
                    message: currentError,
                    action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                        Task { await refreshCurrent() }
                    }
                )
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayedProjects.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: filter == .archived ? "archivebox" : "folder")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text(filter == .archived ? "No archived projects" : "No projects yet")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if filter == .active && connection.canWriteWorkspace && projectStore.supportsCanonicalProjects {
                    Button("Create Project") {
                        showCreateSheet = true
                    }
                    .font(JazFont.ui(14, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(displayedProjects) { project in
                    Button {
                        if project.isLegacyFolder {
                            navigation.showNewChat(projectPath: project.legacyFolderPath)
                        } else {
                            navigation.showProject(project.id)
                        }
                    } label: {
                        projectRow(project)
                    }
                    .listRowBackground(JazTheme.surface)
                    .contextMenu {
                        ProjectContextMenuItems(
                            project: project,
                            onEdit: { editingProject = $0 },
                            onRequestDelete: { deletingProject = $0 }
                        )
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .shimmerRefreshable {
                await refreshCurrent()
            }
        }
    }

    private func projectRow(_ project: JazProject) -> some View {
        let chatCount = sessionStore.sessions.filter { $0.spaceID == project.id && $0.archived != true }.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if project.starred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .accessibilityLabel("Starred")
                    }
                    Text(project.name)
                        .font(JazFont.ui(16, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                }
                if !project.description.trimmed.isEmpty {
                    Text(project.description.trimmed)
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if chatCount > 0 {
                        Text("\(chatCount) \(chatCount == 1 ? "chat" : "chats")")
                    }
                    if let files = project.fileCount, files > 0 {
                        Text("\(files) \(files == 1 ? "file" : "files")")
                    }
                    if project.isViewer {
                        Text("View only")
                    } else if connection.isCloud {
                        Text(project.visibilityKind.label)
                    }
                }
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
        }
        .padding(.vertical, 4)
    }

    private func refreshCurrent() async {
        if filter == .active {
            await projectStore.refresh()
        } else {
            await projectStore.refreshArchived()
        }
    }
}
