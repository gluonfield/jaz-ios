import SwiftUI

/// One-based 1–9 keyboard shortcut map for the first visible threads.
func threadShortcutMap(for items: [SessionListItem]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
        (item.session.id, offset + 1)
    })
}

struct ThreadListView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expandedSections: Set<String> = []
    @State private var searchQuery = ""
    @State private var showCreateSpace = false
    @AppStorage("threadsSortByProject") private var sortByProject = true
    @AppStorage("threadsCollapsedProjectPaths") private var collapsedProjectPathsJSON = "[]"

    private var trimmedQuery: String { searchQuery.trimmed }
    private var searching: Bool { !trimmedQuery.isEmpty }
    private var visibleItems: [SessionListItem] {
        connection.supportsSpaces
            ? cloudWorkspace.filteredItems(sessionStore.sessionItems)
            : sessionStore.sessionItems
    }
    private var activeSpaceID: String? {
        connection.supportsSpaces ? cloudWorkspace.selectedSpaceFilter.spaceID : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if connection.supportsSpaces && !searching {
                spaceFilterBar
            }
            ZStack {
                content
            }
        }
            .shimmerRefreshable {
                await sessionStore.refreshSessions()
                if connection.isCloud {
                    await cloudWorkspace.refreshSpaces()
                }
                await feedStore.refresh()
                await apps.refresh()
                await plugins.refresh()
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { threadListToolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ThreadSearchDock(
                    query: $searchQuery,
                    onNewChat: connection.canWriteWorkspace ? { navigation.showNewChat(spaceID: activeSpaceID) } : nil
                )
            }
            .sheet(isPresented: $showCreateSpace) {
                CreateSpaceSheet { name, visibility in
                    let created = try await cloudWorkspace.createSpace(name: name, visibility: visibility)
                    cloudWorkspace.selectedSpaceFilter = .space(created.id)
                }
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
        if !connection.isCloud {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort threads", selection: $sortByProject) {
                        Text("Sort by Project").tag(true)
                        Text("Sort by Date").tag(false)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort threads")
            }
        }
        HomeSwitchToolbarItem()
    }

    private var spaceFilterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                spaceChip(title: "All", systemImage: nil, filter: .all)
                spaceChip(title: "Personal", systemImage: "person", filter: .personal)
                ForEach(cloudWorkspace.spaces) { space in
                    spaceChip(title: space.name, systemImage: "square.stack.3d.up", filter: .space(space.id))
                }
                if connection.canWriteWorkspace {
                    Button {
                        showCreateSpace = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.jazSystem(12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink2)
                            .frame(width: 30, height: 30)
                            .background(Capsule().fill(JazTheme.surface))
                            .overlay(Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Create space")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }

    private func spaceChip(title: String, systemImage: String?, filter: CloudSpaceFilter) -> some View {
        let selected = cloudWorkspace.selectedSpaceFilter == filter
        return Button {
            cloudWorkspace.selectedSpaceFilter = filter
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.jazSystem(11, weight: .medium))
                }
                Text(title)
                    .font(JazFont.ui(13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? JazTheme.onPrimary : JazTheme.ink2)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(selected ? JazTheme.primary : JazTheme.surface))
            .overlay {
                if !selected {
                    Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var emptySpaceFilterLabel: String {
        switch cloudWorkspace.selectedSpaceFilter {
        case .all:
            "No threads yet"
        case .personal:
            "No personal threads yet"
        case let .space(id):
            if let name = cloudWorkspace.spaceName(for: id) {
                "No threads in \(name)"
            } else {
                "No threads in this space"
            }
        }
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
        } else if visibleItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text(emptySpaceFilterLabel)
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if connection.canWriteWorkspace {
                    Button {
                        navigation.showNewChat(spaceID: activeSpaceID)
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
        } else if sortByProject && !connection.isCloud {
            ScrollView {
                let sections = displaySections
                let shortcutByID = threadShortcutMap(for: sections.flatMap { section in
                    isCollapsed(section) ? [] : section.items
                })
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        ThreadSectionView(
                            section: section,
                            collapsed: isCollapsed(section),
                            title: title(for: section),
                            selectedID: navigation.selectedSessionID,
                            shortcutByID: shortcutByID,
                            onSelect: { navigation.selectSession($0) },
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
                            onNewThread: {
                                navigation.showNewChat(projectPath: section.key)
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
        SessionGrouping.displaySections(
            from: sessionStore.sessionItems,
            projects: sessionStore.projects,
            expandedProjectKeys: expandedSections
        )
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

    private func title(for section: SessionDisplaySection) -> String? {
        switch section.kind {
        case .pinned, .project:
            section.label
        case .ungrouped:
            displaySections.count > 1 ? "Recent" : nil
        }
    }
}

struct AllThreadsView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        content
            .jazScrollEdgeFade(top: 92)
            .background(JazTheme.bg.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                header
            }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if horizontalSizeClass == .compact {
                Button {
                    navigation.route = nil
                } label: {
                    CircularChromeButton(systemImage: "chevron.left")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Back to thread list")
            }

            Spacer()

            VStack(spacing: 2) {
                Text("All threads")
                    .font(.jazSystem(17, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(countLabel)
                    .font(.jazSystem(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }

            Spacer()

            if connection.canWriteWorkspace {
                Button {
                    navigation.showNewChat()
                } label: {
                    CircularChromeButton(systemImage: "plus")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Start new chat")
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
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
    var collapsed: Bool
    var title: String?
    var selectedID: String?
    var shortcutByID: [String: Int] = [:]
    var onSelect: (String) -> Void
    var onShowMore: () -> Void
    var onToggleCollapse: () -> Void
    var onNewThread: () -> Void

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
            .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(title) project")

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
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity)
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

private struct CreateSpaceSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onCreate: (String, String) async throws -> Void

    @State private var name = ""
    @State private var visibility = "team"
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Space") {
                    TextField("Name (e.g. Engineering)", text: $name)
                        .autocorrectionDisabled()
                    Picker("Visibility", selection: $visibility) {
                        Text("Team").tag("team")
                        Text("Private").tag("private")
                    }
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Creating…" : "Create") {
                        Task { await create() }
                    }
                    .disabled(saving || name.trimmed.isEmpty)
                }
            }
        }
    }

    private func create() async {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await onCreate(trimmed, visibility)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
