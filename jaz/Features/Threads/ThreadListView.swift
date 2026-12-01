import SwiftUI

/// One-based 1–9 keyboard shortcut map for the first visible threads.
func threadShortcutMap(for items: [SessionListItem]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
        (item.session.id, offset + 1)
    })
}

struct ThreadListView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expandedSections: Set<String> = []
    @State private var searchQuery = ""
    @State private var showCreateProject = false
    @State private var editingProject: JazProject?
    @State private var deletingProject: JazProject?
    @AppStorage("threadsSortByProject") private var sortByProject = true
    @AppStorage("threadsCollapsedProjectPaths") private var collapsedProjectPathsJSON = "[]"

    private var trimmedQuery: String { searchQuery.trimmed }
    private var searching: Bool { !trimmedQuery.isEmpty }
    private var visibleItems: [SessionListItem] { sessionStore.sessionItems }
    private var usesLegacyFolderGrouping: Bool { !connection.isCloud && projectStore.isLegacyFallback }

    var body: some View {
        ZStack {
            content
        }
            .shimmerRefreshable {
                await sessionStore.refreshSessions()
                await projectStore.refresh()
                await feedStore.refresh()
                await apps.refresh()
                await plugins.refresh()
            }
            .jazTopEdgeFade()
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { threadListToolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ThreadSearchDock(
                    query: $searchQuery,
                    onNewChat: connection.canWriteWorkspace ? { navigation.showNewChat() } : nil
                )
            }
            .sheet(isPresented: $showCreateProject) {
                ProjectEditorSheet(project: nil) { created in
                    navigation.showProject(created.id)
                }
            }
            .sheet(item: $editingProject) { project in
                ProjectEditorSheet(project: project)
            }
            .confirmationDialog(
                "Delete \(deletingProject?.name ?? "project")?",
                isPresented: Binding(
                    get: { deletingProject != nil },
                    set: { if !$0 { deletingProject = nil } }
                ),
                titleVisibility: .visible,
                presenting: deletingProject
            ) { project in
                Button("Delete Project", role: .destructive) {
                    Task { await deleteProject(project) }
                }
                Button("Cancel", role: .cancel) {
                    deletingProject = nil
                }
            } message: { project in
                Text("This permanently deletes \(project.name), its instructions, memory, and files. Chats stay unfiled.")
            }
            .task(id: searchQuery) {
                let query = trimmedQuery
                guard !query.isEmpty else {
                    sessionStore.clearThreadSearch()
                    return
                }
                // Debounce: .task(id:) cancels this on the next keystroke.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await sessionStore.searchThreads(query: query)
            }
    }


    @ToolbarContentBuilder
    private var threadListToolbar: some ToolbarContent {
        HomeLeadingToolbar()
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort threads", selection: $sortByProject) {
                    Text("Sort by Project").tag(true)
                    Text("Sort by Date").tag(false)
                }
                if projectStore.supportsCanonicalProjects {
                    Divider()
                    Button {
                        navigation.showProjects()
                    } label: {
                        Label("All projects", systemImage: "folder")
                    }
                    if connection.canWriteWorkspace {
                        Button {
                            showCreateProject = true
                        } label: {
                            Label("New project", systemImage: "plus")
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .accessibilityLabel("Sort threads")
        }
        HomeSwitchToolbarItem()
    }

    @ViewBuilder
    private var content: some View {
        if searching {
            searchResultsView
        } else if sessionStore.isLoadingSessions && sessionStore.sessionItems.isEmpty {
            ScrollView {
                SkeletonRows(count: 9)
                    .padding(14)
            }
        } else if let error = sessionStore.sessionsError, sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.danger)
                Text("Could not load threads")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await sessionStore.refreshSessions() }
                }
                .font(JazFont.ui(13, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleItems.isEmpty && (!sortByProject || displaySections.isEmpty) {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("No threads yet")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if connection.canWriteWorkspace {
                    Button {
                        navigation.showNewChat()
                    } label: {
                        Text("Start new chat")
                            .font(JazFont.ui(13, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("View-only access to this workspace.")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sortByProject {
            ScrollView {
                let sections = displaySections
                let shortcutByID = threadShortcutMap(for: sections.flatMap { section in
                    isCollapsed(section) ? [] : section.items
                })
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        let canonicalProject = usesLegacyFolderGrouping
                            ? nil
                            : projectStore.project(for: section.key)
                        let canStartInSection = connection.canWriteWorkspace
                            && (canonicalProject?.canContribute ?? true)
                        ThreadSectionView(
                            section: section,
                            project: canonicalProject,
                            collapsed: isCollapsed(section),
                            title: title(for: section, in: sections),
                            groupNoun: "project",
                            selectedID: navigation.selectedSessionID,
                            shortcutByID: shortcutByID,
                            onSelect: { navigation.selectSession($0) },
                            onOpenProject: canonicalProject.map { project in
                                { navigation.showProject(project.id) }
                            },
                            onShowMore: {
                                if section.kind == .ungrouped {
                                    navigation.showAllThreads()
                                } else {
                                    expandedSections.insert(section.key)
                                }
                            },
                            onToggleCollapse: {
                                toggleProjectCollapse(section.key)
                            },
                            onNewThread: canStartInSection ? {
                                if usesLegacyFolderGrouping {
                                    navigation.showNewChat(projectPath: section.key)
                                } else {
                                    navigation.showNewChat(spaceID: section.key)
                                }
                            } : nil,
                            onEditProject: canonicalProject.flatMap { project in
                                projectStore.canManage(project) ? { editingProject = project } : nil
                            },
                            onToggleStarProject: canonicalProject.flatMap { project in
                                projectStore.canManage(project) ? { Task { await toggleStarProject(project) } } : nil
                            },
                            onArchiveProject: canonicalProject.flatMap { project in
                                projectStore.canManage(project) ? { Task { await archiveProject(project) } } : nil
                            },
                            onDeleteProject: canonicalProject.flatMap { project in
                                projectStore.canManage(project) ? { deletingProject = project } : nil
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
                .animation(.threadListMembership(reduceMotion: reduceMotion), value: sessionStore.sessionItems.map(\.id))
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            ScrollView {
                // No outer horizontal padding: ThreadRow already insets its content
                // 14pt, so this matches the grouped rows' left alignment exactly.
                let items = visibleItems
                ThreadRowList(
                    items: items,
                    shortcuts: threadShortcutMap(for: items),
                    showsPinIcon: true
                )
                .padding(.vertical, 4)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var searchResultsView: some View {
        ScrollView {
            if let error = sessionStore.threadSearchError, sessionStore.threadSearchResults.isEmpty {
                searchStatus(icon: "exclamationmark.triangle", title: "Search failed", detail: error)
            } else if sessionStore.threadSearchResults.isEmpty {
                if sessionStore.isSearchingThreads {
                    SkeletonRows(count: 6)
                        .padding(14)
                } else {
                    searchStatus(
                        icon: "magnifyingglass",
                        title: "No matches",
                        detail: "No threads found for \"\(trimmedQuery)\"."
                    )
                }
            } else {
                // Match the main thread list exactly: ThreadRow already insets its
                // content 14pt, so no extra horizontal padding and the same 4pt
                // vertical inset — search results shouldn't read wider or looser.
                ThreadRowList(items: searchListItems)
                    .padding(.vertical, 4)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// Map backend search hits to the same `SessionListItem` the list renders,
    /// preferring the already-loaded session so status/pin state stay accurate.
    private var searchListItems: [SessionListItem] {
        let loaded = Dictionary(
            sessionStore.sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return sessionStore.threadSearchResults.map { result in
            SessionListItem(session: loaded[result.threadID] ?? result.asSession, child: false)
        }
    }

    private func searchStatus(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.jazSystem(22, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text(title)
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(detail)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .padding(.horizontal, 28)
    }

    private var displaySections: [SessionDisplaySection] {
        if usesLegacyFolderGrouping {
            return SessionGrouping.displaySections(
                from: sessionStore.sessions,
                projects: sessionStore.projects,
                spaces: [],
                expandedProjectKeys: expandedSections
            )
        }
        return SessionGrouping.displaySections(
            from: sessionStore.sessions,
            projects: [],
            spaces: projectStore.supportsCanonicalProjects ? projectStore.projects : [],
            expandedProjectKeys: expandedSections,
            includeEmptySpaces: true
        )
    }

    private func toggleStarProject(_ project: JazProject) async {
        do {
            let updated = try await projectStore.toggleStar(id: project.id)
            toastStore.show(updated.starred ? "Starred \(updated.name)" : "Unstarred \(updated.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func archiveProject(_ project: JazProject) async {
        do {
            _ = try await projectStore.setArchived(id: project.id, archived: true)
            toastStore.show("Archived \(project.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func deleteProject(_ project: JazProject) async {
        do {
            try await projectStore.deleteProject(id: project.id)
            deletingProject = nil
            toastStore.show("Deleted \(project.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func isCollapsed(_ section: SessionDisplaySection) -> Bool {
        section.kind == .project && collapsedProjectPaths.contains(section.key)
    }

    private var collapsedProjectPaths: Set<String> {
        guard let data = collapsedProjectPathsJSON.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(paths)
    }

    private func toggleProjectCollapse(_ path: String) {
        var paths = collapsedProjectPaths
        if paths.remove(path) == nil {
            paths.insert(path)
        }
        guard let data = try? JSONEncoder().encode(paths.sorted()),
              let json = String(data: data, encoding: .utf8)
        else { return }
        collapsedProjectPathsJSON = json
    }

    private func title(for section: SessionDisplaySection, in sections: [SessionDisplaySection]) -> String? {
        switch section.kind {
        case .pinned, .project:
            section.label
        case .ungrouped:
            sections.count > 1 ? "Recent" : nil
        }
    }
}

struct AllThreadsView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        content
            .jazTopEdgeFade()
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("All threads")
            .navigationSubtitle(countLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if connection.canWriteWorkspace {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            navigation.showNewChat()
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Start new chat")
                        .keyboardShortcut("n", modifiers: .command)
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if sessionStore.isLoadingSessions && sessionStore.sessionItems.isEmpty {
            ScrollView {
                SkeletonRows(count: 11)
                    .padding(18)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
            }
            .shimmerRefreshable {
                await sessionStore.refreshSessions()
            }
        } else if let error = sessionStore.sessionsError, sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.jazSystem(25, weight: .medium))
                    .foregroundStyle(JazTheme.danger)
                Text("Could not load threads")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button {
                    Task { await sessionStore.refreshSessions() }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 2)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left")
                    .font(.jazSystem(25, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("No threads yet")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if connection.canWriteWorkspace {
                    Button {
                        navigation.showNewChat()
                    } label: {
                        Label("Start new chat", systemImage: "plus")
                            .font(JazFont.ui(13, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                let items = sessionStore.sessionItems
                ThreadRowList(items: items, shortcuts: threadShortcutMap(for: items))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .shimmerRefreshable {
                await sessionStore.refreshSessions()
            }
        }
    }

    private var countLabel: String {
        if sessionStore.isLoadingSessions && sessionStore.sessionItems.isEmpty {
            return "Loading"
        }
        let count = sessionStore.sessionItems.count
        let suffix = "thread"
        return "\(count) \(count == 1 ? suffix : "\(suffix)s")"
    }
}

private struct ThreadSectionView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var section: SessionDisplaySection
    var project: JazProject? = nil
    var collapsed: Bool
    var title: String?
    var groupNoun = "project"
    var selectedID: String?
    var shortcutByID: [String: Int] = [:]
    var onSelect: (String) -> Void
    var onOpenProject: (() -> Void)? = nil
    var onShowMore: () -> Void
    var onToggleCollapse: () -> Void
    var onNewThread: (() -> Void)?
    var onEditProject: (() -> Void)? = nil
    var onToggleStarProject: (() -> Void)? = nil
    var onArchiveProject: (() -> Void)? = nil
    var onDeleteProject: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                if section.kind == .project {
                    projectHeader(title)
                } else {
                    sectionHeader(title)
                }
            }

            CollapsibleThreadSectionContent(
                collapsed: collapsed,
                animation: disclosureAnimation
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(spacing: 2) {
                        ForEach(section.items) { item in
                            ThreadRow(
                                item: item,
                                selected: selectedID == item.session.id,
                                shortcutIndex: shortcutByID[item.session.id]
                            ) {
                                onSelect(item.session.id)
                            }
                            .transition(.threadRowMembership)
                        }
                    }

                    if section.canExpand {
                        Button(action: onShowMore) {
                            HStack(spacing: 6) {
                                Text(expandTitle)
                                    .font(.jazSystem(14, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.jazSystem(10, weight: .bold))
                            }
                            .foregroundStyle(JazTheme.ink2)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .accessibilityLabel(expandTitle)
                    }
                }
                .padding(.top, title == nil ? 0 : 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.jazSystem(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 36)
        .frame(maxWidth: .infinity)
    }

    private func projectHeader(_ title: String) -> some View {
        HStack(spacing: 0) {
            if let onOpenProject {
                Button(action: onToggleCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.jazSystem(10, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                        .animation(disclosureAnimation, value: collapsed)
                        .frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(title) \(groupNoun)")

                Button(action: onOpenProject) {
                    HStack(spacing: 6) {
                        if project?.starred == true {
                            Image(systemName: "star.fill")
                                .font(.jazSystem(11, weight: .semibold))
                                .foregroundStyle(JazTheme.primary)
                                .accessibilityHidden(true)
                        }
                        Text(title)
                            .font(.jazSystem(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if project?.isViewer == true {
                            Image(systemName: "eye")
                                .font(.jazSystem(11, weight: .medium))
                                .foregroundStyle(JazTheme.ink3)
                                .accessibilityLabel("View only")
                        }
                        Spacer(minLength: 8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Open \(title) project")
            } else {
                Button(action: onToggleCollapse) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.jazSystem(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Image(systemName: "chevron.down")
                            .font(.jazSystem(10, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .animation(disclosureAnimation, value: collapsed)

                        Spacer(minLength: 8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(title) \(groupNoun)")
            }

            if let onNewThread {
                Button(action: onNewThread) {
                    Image(systemName: "square.and.pencil")
                        .font(.jazSystem(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Start new chat in \(title)")
            }
        }
        .padding(.leading, onOpenProject == nil ? 16 : 8)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity)
        .contextMenu {
            if let onOpenProject {
                Button(action: onOpenProject) {
                    Label("Open project", systemImage: "folder")
                }
            }
            if let onNewThread {
                Button(action: onNewThread) {
                    Label("New chat", systemImage: "square.and.pencil")
                }
            }
            if let onEditProject {
                Button(action: onEditProject) {
                    Label("Edit project", systemImage: "pencil")
                }
            }
            if let onToggleStarProject {
                Button(action: onToggleStarProject) {
                    Label(
                        project?.starred == true ? "Unstar" : "Star",
                        systemImage: project?.starred == true ? "star.slash" : "star"
                    )
                }
            }
            if let onArchiveProject {
                Button(action: onArchiveProject) {
                    Label("Archive project", systemImage: "archivebox")
                }
            }
            if let onDeleteProject {
                Divider()
                Button(role: .destructive, action: onDeleteProject) {
                    Label("Delete project", systemImage: "trash")
                }
            }
        }
    }

    private var disclosureAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private var expandTitle: String {
        switch section.kind {
        case .project:
            "Show \(section.total - section.items.count) more"
        case .ungrouped:
            "Show all threads"
        case .pinned:
            "Show more"
        }
    }
}

private struct CollapsibleThreadSectionContent<Content: View>: View {
    let collapsed: Bool
    let animation: Animation?
    let content: Content

    @State private var measuredHeight: CGFloat?

    init(
        collapsed: Bool,
        animation: Animation?,
        @ViewBuilder content: () -> Content
    ) {
        self.collapsed = collapsed
        self.animation = animation
        self.content = content()
    }

    var body: some View {
        content
            // Keep the natural height measurable even while the outer frame is
            // collapsed to zero. Rows never translate outside this container.
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: CollapsibleThreadSectionHeightKey.self,
                        value: geometry.size.height
                    )
                }
            }
            .frame(height: visibleHeight, alignment: .top)
            .clipped()
            .opacity(collapsed ? 0 : 1)
            .allowsHitTesting(!collapsed)
            .accessibilityHidden(collapsed)
            .animation(animation, value: collapsed)
            .onPreferenceChange(CollapsibleThreadSectionHeightKey.self) { height in
                guard height > 0,
                      measuredHeight == nil || abs((measuredHeight ?? 0) - height) > 0.5
                else { return }
                measuredHeight = height
            }
    }

    private var visibleHeight: CGFloat? {
        collapsed ? 0 : measuredHeight
    }
}

private struct CollapsibleThreadSectionHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ThreadSearchDock: View {
    @Binding var query: String
    let onNewChat: (() -> Void)?
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Image(systemName: "magnifyingglass")
                    .font(.jazSystem(21, weight: .regular))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                TextField("Search threads", text: $query)
                    .font(.jazSystem(18))
                    .foregroundStyle(JazTheme.ink)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .accessibilityLabel("Search threads")
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.jazSystem(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .jazInputSurface()
            if searchFocused {
                Button {
                    query = ""
                    searchFocused = false
                } label: {
                    Text("Cancel")
                        .font(.jazSystem(18))
                        .foregroundStyle(JazTheme.ink)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel search")
                .keyboardShortcut(.cancelAction)
            } else if let onNewChat {
                Button {
                    onNewChat()
                } label: {
                    Image(systemName: "plus")
                        .font(.jazSystem(21, weight: .semibold))
                        .foregroundStyle(JazTheme.bg)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(JazTheme.ink))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Start new chat")
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

}
