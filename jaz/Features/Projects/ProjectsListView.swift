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

    private var chatCounts: [String: Int] {
        sessionStore.sessions.reduce(into: [String: Int]()) { counts, session in
            if let id = session.spaceID, session.archived != true {
                counts[id, default: 0] += 1
            }
        }
    }

    var body: some View {
        Group { content }
        .background(JazTheme.bg.ignoresSafeArea())
        .navigationTitle(filter == .active ? "Projects" : "Archived projects")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchQuery, prompt: "Search projects")
        .toolbar {
            if projectStore.supportsCanonicalProjects {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Projects", selection: $filter) {
                            ForEach(Filter.allCases) { item in
                                Label(item.rawValue, systemImage: item == .active ? "folder" : "archivebox").tag(item)
                            }
                        }
                    } label: {
                        Image(systemName: filter == .active ? "line.3.horizontal.decrease.circle" : "archivebox.fill")
                    }
                    .accessibilityLabel("Filter projects")
                    .accessibilityValue(filter.rawValue)
                }
            }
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
            NewProjectSheet { created in
                navigation.showProject(created.id)
            }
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
        } else if displayedProjects.isEmpty && !searchQuery.trimmed.isEmpty {
            ContentUnavailableView.search(text: searchQuery)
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
            let counts = chatCounts
            List {
                ForEach(displayedProjects) { project in
                    Button {
                        if project.isLegacyFolder {
                            navigation.showNewChat(projectPath: project.legacyFolderPath)
                        } else {
                            navigation.showProject(project.id)
                        }
                    } label: {
                        projectRow(project, chatCount: counts[project.id, default: 0])
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowSeparatorTint(JazTheme.borderDim)
                    .contextMenu {
                        ProjectContextMenuItems(
                            project: project,
                            onRequestDelete: { deletingProject = $0 }
                        )
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .shimmerRefreshable {
                await refreshCurrent()
            }
        }
    }

    private func projectRow(_ project: JazProject, chatCount: Int) -> some View {
        let details = metadata(project, chatCount: chatCount)
        return HStack(spacing: 14) {
            Image(systemName: project.archived ? "archivebox.fill" : "folder.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.title2)
                .foregroundStyle(JazTheme.ink2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .font(.headline)
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(2)
                if !project.description.trimmed.isEmpty {
                    Text(project.description.trimmed)
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                }
                if !details.isEmpty {
                    Text(details)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(JazTheme.ink2)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(JazTheme.ink3)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 16)
        .contentShape(Rectangle())
    }

    private func metadata(_ project: JazProject, chatCount: Int) -> String {
        var parts: [String] = []
        if project.paused && !project.archived { parts.append("Paused") }
        if chatCount > 0 { parts.append(chatCount == 1 ? "1 chat" : "\(chatCount) chats") }
        if let files = project.fileCount, files > 0 { parts.append(files == 1 ? "1 file" : "\(files) files") }
        if project.isViewer {
            parts.append("View only")
        } else if connection.isCloud {
            parts.append(project.visibilityKind.label)
        }
        return parts.joined(separator: " · ")
    }

    private func refreshCurrent() async {
        if filter == .active {
            await projectStore.refresh()
        } else {
            await projectStore.refreshArchived()
        }
    }
}
