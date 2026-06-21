import SwiftUI

struct CircularChromeButton: View {
    var systemImage: String
    var size: CGFloat = 36
    var iconSize: CGFloat = 14

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(JazTheme.ink)
            .frame(width: size, height: size)
            .background(
                Circle().fill(JazTheme.surface2)
            )
            .overlay(
                Circle().strokeBorder(JazTheme.border, lineWidth: 0.5)
            )
    }
}

struct ThreadListView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThreadSearchStore.self) private var threadSearch
    @Environment(NavigationStore.self) private var navigation

    @State private var expandedSections: Set<String> = []
    @State private var showArchivedThreads = false
    @State private var movingProjectPath: String?
    @State private var projectActionError: String?
    @State private var threadSearchQuery = ""
    @FocusState private var threadSearchFocused: Bool

    var body: some View {
        content
            .refreshable {
                await sessionStore.refreshSessions()
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { threadListToolbar }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                bottomDock
            }
        .sheet(isPresented: $showArchivedThreads) {
            ArchivedThreadsSheet()
        }
        .alert("Project action failed", isPresented: Binding(
            get: { projectActionError != nil },
            set: { if !$0 { projectActionError = nil } }
        )) {
            Button("OK", role: .cancel) { projectActionError = nil }
        } message: {
            Text(projectActionError ?? "")
        }
        .task(id: threadSearchQuery.trimmed) {
            await scheduleRemoteThreadSearch(query: threadSearchQuery, store: threadSearch, limit: 18)
        }
    }

    @ToolbarContentBuilder
    private var threadListToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button {
                    navigation.showQuickSwitcher()
                } label: {
                    Label("Quick switcher", systemImage: "command")
                }
                .keyboardShortcut("k", modifiers: .command)

                Button {
                    Task { await sessionStore.refreshSessions() }
                } label: {
                    Label("Refresh threads", systemImage: "arrow.clockwise")
                }

                Button {
                    showArchivedThreads = true
                } label: {
                    Label("Archived threads", systemImage: "archivebox")
                }

                Divider()

                if !connection.baseURL.isEmpty {
                    Text(connection.baseURL)
                }

                Button(role: .destructive) {
                    services.signOut()
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "line.3.horizontal")
            }
            .accessibilityLabel("Open menu")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showArchivedThreads = true
            } label: {
                Image(systemName: "archivebox")
            }
            .accessibilityLabel("Archived threads")
        }
    }

    private var bottomDock: some View {
        VStack(spacing: 10) {
            // Native-feeling bottom search bar — same visual weight as a
            // UISearchBar (44pt tall, surface2 capsule, leading magnifier,
            // trailing field-clear and slide-in Cancel button).
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink3)

                    TextField("Search threads", text: $threadSearchQuery)
                        .font(.system(size: 16))
                        .foregroundStyle(JazTheme.ink)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .focused($threadSearchFocused)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !threadSearchQuery.isEmpty {
                        Button {
                            threadSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(JazTheme.ink3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search text")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Capsule().fill(JazTheme.surface2))

                if threadSearchFocused || !threadSearchQuery.isEmpty {
                    Button("Cancel") {
                        threadSearchQuery = ""
                        threadSearchFocused = false
                    }
                    .font(.system(size: 16))
                    .foregroundStyle(JazTheme.primary)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .accessibilityLabel("Dismiss search")
                }
            }
            .animation(.easeOut(duration: 0.18), value: threadSearchFocused)
            .animation(.easeOut(duration: 0.18), value: threadSearchQuery.isEmpty)
            .padding(.horizontal, 16)

            HStack {
                Spacer()
                Button {
                    navigation.showNewChat()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                        Text("New chat")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .background(Capsule().fill(JazTheme.primary))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Start new chat")
                .keyboardShortcut("n", modifiers: .command)
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var content: some View {
        if sessionStore.isLoadingSessions && sessionStore.sessionItems.isEmpty {
            ScrollView {
                SkeletonRows(count: 9)
                    .padding(14)
            }
        } else if let error = sessionStore.sessionsError, sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 24, weight: .medium))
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
        } else if sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("No threads yet")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Button {
                    navigation.showNewChat()
                } label: {
                    Text("Start new chat")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if searchActive && filteredSessionItems.isEmpty && !threadSearchStateVisible {
            SearchEmptyState(query: threadSearchQuery) {
                threadSearchQuery = ""
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                let sections = displaySections
                let projectKeys = sections.compactMap { section in
                    section.kind == .project ? section.key : nil
                }
                let shortcutByID = shortcutMap(for: sections.flatMap(\.items))
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        ThreadSectionView(
                            section: section,
                            title: title(for: section),
                            selectedID: selectedSessionID,
                            shortcutByID: shortcutByID,
                            canMoveUp: projectCanMove(section, in: projectKeys, direction: .up),
                            canMoveDown: projectCanMove(section, in: projectKeys, direction: .down),
                            moving: movingProjectPath == section.key,
                            onSelect: { navigation.selectSession($0) },
                            onNewInProject: { navigation.showNewChat(projectPath: $0) },
                            onExpand: {
                                if section.kind == .ungrouped {
                                    navigation.showAllThreads()
                                } else {
                                    expandedSections.insert(section.key)
                                }
                            },
                            onMoveProject: { path, direction in
                                Task {
                                    await moveProject(path, direction: direction, visibleProjectPaths: projectKeys)
                                }
                            }
                        )
                    }

                    if threadSearchStateVisible {
                        ThreadSearchResultsSection(
                            results: currentThreadSearchResults,
                            query: threadSearchQuery.trimmed,
                            isSearching: threadSearchIsSearching,
                            unavailable: threadSearchUnavailable,
                            error: threadSearchError,
                            selectedID: selectedSessionID
                        ) { result in
                            navigation.selectSession(result.threadID, messageSeq: result.messageSeq)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var selectedSessionID: String? {
        if case let .session(selected) = navigation.route {
            return selected
        }
        return nil
    }

    private var displaySections: [SessionDisplaySection] {
        let expandedKeys = searchActive
            ? Set(filteredSessionItems.map(sectionKey))
            : expandedSections
        return SessionGrouping.displaySections(
            from: filteredSessionItems,
            projects: sessionStore.projects,
            expandedKeys: expandedKeys
        )
    }

    private var filteredSessionItems: [SessionListItem] {
        SessionGrouping.filterItems(
            sessionStore.sessionItems,
            projects: sessionStore.projects,
            query: threadSearchQuery
        )
    }

    private var threadSearchResultCount: Int {
        filteredSessionItems.count + currentThreadSearchResults.count
    }

    private var currentThreadSearchResults: [ThreadSearchResult] {
        guard threadSearchMatchesQuery else { return [] }
        return threadSearch.results
    }

    private var threadSearchStateVisible: Bool {
        guard threadSearchMatchesQuery else { return false }
        return threadSearch.isSearching ||
            threadSearch.unavailable ||
            threadSearch.error != nil ||
            !threadSearch.results.isEmpty
    }

    private var threadSearchIsSearching: Bool {
        threadSearchMatchesQuery && threadSearch.isSearching
    }

    private var threadSearchUnavailable: Bool {
        threadSearchMatchesQuery && threadSearch.unavailable
    }

    private var threadSearchError: String? {
        threadSearchMatchesQuery ? threadSearch.error : nil
    }

    private var threadSearchMatchesQuery: Bool {
        let trimmed = threadSearchQuery.trimmed
        return trimmed.count >= 2 && threadSearch.query == trimmed
    }

    private var searchActive: Bool {
        !threadSearchQuery.trimmed.isEmpty
    }

    private func sectionKey(for item: SessionListItem) -> String {
        if item.session.pinned == true { return "pinned" }
        let path = item.session.runtimeRef?.projectPath?.trimmed ?? item.session.runtimeRef?.cwd?.trimmed ?? ""
        guard !path.isEmpty,
              sessionStore.projects.contains(where: { $0.path == path })
        else { return "ungrouped" }
        return path
    }

    private func shortcutMap(for items: [SessionListItem]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
            (item.session.id, offset + 1)
        })
    }

    private func title(for section: SessionDisplaySection) -> String? {
        switch section.kind {
        case .pinned, .project:
            section.label
        case .ungrouped:
            displaySections.count > 1 ? "Recent" : nil
        }
    }

    private func projectCanMove(_ section: SessionDisplaySection, in projectKeys: [String], direction: ProjectMoveDirection) -> Bool {
        guard section.kind == .project,
              let index = projectKeys.firstIndex(of: section.key)
        else { return false }
        switch direction {
        case .up:
            return index > projectKeys.startIndex
        case .down:
            return index < projectKeys.index(before: projectKeys.endIndex)
        }
    }

    private func moveProject(
        _ path: String,
        direction: ProjectMoveDirection,
        visibleProjectPaths: [String]
    ) async {
        guard movingProjectPath == nil else { return }
        movingProjectPath = path
        projectActionError = await sessionStore.moveProject(
            path: path,
            direction: direction,
            visibleProjectPaths: visibleProjectPaths
        )
        movingProjectPath = nil
    }
}

struct AllThreadsView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThreadSearchStore.self) private var threadSearch
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var threadSearchQuery = ""
    @FocusState private var threadSearchFocused: Bool

    var body: some View {
        content
            .background(JazTheme.bg.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                header
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                ThreadSearchBar(
                    query: $threadSearchQuery,
                    focused: $threadSearchFocused,
                    resultCount: threadSearchResultCount,
                    totalCount: sessionStore.sessionItems.count,
                    placeholder: "Search all threads"
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .task(id: threadSearchQuery.trimmed) {
                await scheduleRemoteThreadSearch(query: threadSearchQuery, store: threadSearch, limit: 30)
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
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(countLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }

            Spacer()

            Button {
                navigation.showQuickSwitcher()
            } label: {
                CircularChromeButton(systemImage: "command")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Open quick switcher")

            Button {
                navigation.showNewChat()
            } label: {
                CircularChromeButton(systemImage: "plus")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Start new chat")
            .keyboardShortcut("n", modifiers: .command)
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
            .refreshable {
                await sessionStore.refreshSessions()
            }
        } else if let error = sessionStore.sessionsError, sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 25, weight: .medium))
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
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("No threads yet")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Button {
                    navigation.showNewChat()
                } label: {
                    Label("Start new chat", systemImage: "plus")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if searchActive && filteredSessionItems.isEmpty && !threadSearchStateVisible {
            SearchEmptyState(query: threadSearchQuery) {
                threadSearchQuery = ""
                threadSearchFocused = true
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                let shortcutByID = shortcutMap(for: filteredSessionItems)
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !filteredSessionItems.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(filteredSessionItems) { item in
                                ThreadRow(
                                    item: item,
                                    selected: selectedSessionID == item.session.id,
                                    shortcutIndex: shortcutByID[item.session.id]
                                ) {
                                    navigation.selectSession(item.session.id)
                                }
                            }
                        }
                    }

                    if threadSearchStateVisible {
                        ThreadSearchResultsSection(
                            results: currentThreadSearchResults,
                            query: threadSearchQuery.trimmed,
                            isSearching: threadSearchIsSearching,
                            unavailable: threadSearchUnavailable,
                            error: threadSearchError,
                            selectedID: selectedSessionID
                        ) { result in
                            navigation.selectSession(result.threadID, messageSeq: result.messageSeq)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .refreshable {
                await sessionStore.refreshSessions()
            }
        }
    }

    private var selectedSessionID: String? {
        if case let .session(selected) = navigation.route {
            return selected
        }
        return nil
    }

    private var countLabel: String {
        if sessionStore.isLoadingSessions && sessionStore.sessionItems.isEmpty {
            return "Loading"
        }
        if searchActive {
            let count = threadSearchResultCount
            return "\(count) \(count == 1 ? "match" : "matches")"
        }
        let count = filteredSessionItems.count
        let suffix = "thread"
        return "\(count) \(count == 1 ? suffix : "\(suffix)s")"
    }

    private var filteredSessionItems: [SessionListItem] {
        SessionGrouping.filterItems(
            sessionStore.sessionItems,
            projects: sessionStore.projects,
            query: threadSearchQuery
        )
    }

    private var threadSearchResultCount: Int {
        filteredSessionItems.count + currentThreadSearchResults.count
    }

    private var currentThreadSearchResults: [ThreadSearchResult] {
        guard threadSearchMatchesQuery else { return [] }
        return threadSearch.results
    }

    private var threadSearchStateVisible: Bool {
        guard threadSearchMatchesQuery else { return false }
        return threadSearch.isSearching ||
            threadSearch.unavailable ||
            threadSearch.error != nil ||
            !threadSearch.results.isEmpty
    }

    private var threadSearchIsSearching: Bool {
        threadSearchMatchesQuery && threadSearch.isSearching
    }

    private var threadSearchUnavailable: Bool {
        threadSearchMatchesQuery && threadSearch.unavailable
    }

    private var threadSearchError: String? {
        threadSearchMatchesQuery ? threadSearch.error : nil
    }

    private var threadSearchMatchesQuery: Bool {
        let trimmed = threadSearchQuery.trimmed
        return trimmed.count >= 2 && threadSearch.query == trimmed
    }

    private var searchActive: Bool {
        !threadSearchQuery.trimmed.isEmpty
    }

    private func shortcutMap(for items: [SessionListItem]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
            (item.session.id, offset + 1)
        })
    }
}

private func scheduleRemoteThreadSearch(
    query: String,
    store: ThreadSearchStore,
    limit: Int
) async {
    let trimmed = query.trimmed
    guard trimmed.count >= 2 else {
        store.clear()
        return
    }

    store.prepare(query: trimmed)
    do {
        try await Task.sleep(for: .milliseconds(220))
    } catch {
        return
    }
    guard !Task.isCancelled else { return }
    await store.search(query: trimmed, limit: limit)
}

struct ThreadSearchResultsSection: View {
    var results: [ThreadSearchResult]
    var query: String
    var isSearching: Bool
    var unavailable: Bool
    var error: String?
    var selectedID: String?
    var onSelect: (ThreadSearchResult) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header

            if isSearching && results.isEmpty {
                ThreadSearchSkeletonRows()
            } else if unavailable {
                ThreadSearchInfoRow(
                    systemImage: "text.magnifyingglass",
                    title: "Transcript search unavailable",
                    detail: "This backend only supports thread title search."
                )
            } else if let error, !error.isEmpty {
                ThreadSearchInfoRow(
                    systemImage: "wifi.exclamationmark",
                    title: "Transcript search failed",
                    detail: error
                )
            } else {
                VStack(spacing: 5) {
                    ForEach(results) { result in
                        Button {
                            onSelect(result)
                        } label: {
                            ThreadSearchResultRow(
                                result: result,
                                query: query,
                                selected: selectedID == result.threadID
                            )
                        }
                        .buttonStyle(PressableButtonStyle())
                        .accessibilityLabel(result.accessibilityLabel)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Text("Transcript matches")
                .font(JazFont.ui(11, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
            if !results.isEmpty {
                Text("\(results.count)")
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Capsule().fill(JazTheme.surface2))
            } else if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.primary)
            }
            Spacer(minLength: 8)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
    }
}

private struct ThreadSearchResultRow: View {
    var result: ThreadSearchResult
    var query: String
    var selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            statusMarker

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Text(threadSearchAttributedText(result.displayTitle, query: query))
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if result.archived == true {
                        ThreadSearchChip(label: "archived", systemImage: "archivebox")
                    }
                }

                if let snippet = result.visibleSnippet {
                    Text(threadSearchAttributedText(snippet, query: query, useMarkers: true))
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    if let roleLabel = result.roleLabel {
                        ThreadSearchChip(label: roleLabel, systemImage: result.roleIcon)
                    }
                    if let runtimeLabel = result.runtimeLabel {
                        ThreadSearchChip(label: runtimeLabel, systemImage: "cpu")
                    }
                    if let messageSeq = result.messageSeq {
                        Text("#\(messageSeq)")
                            .font(JazFont.mono(10, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                Text(RelativeTime.string(from: result.lastAttentionAt))
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
                if let hitCount = result.hitCount, hitCount > 1 {
                    Text("\(hitCount) hits")
                        .font(JazFont.mono(10, weight: .medium))
                        .foregroundStyle(JazTheme.primaryStrong)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(selected ? JazTheme.primarySoft : JazTheme.surface.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(selected ? JazTheme.primary.opacity(0.36) : JazTheme.borderDim, lineWidth: selected ? 1 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
    }

    @ViewBuilder
    private var statusMarker: some View {
        switch result.threadStatus?.trimmed.lowercased() {
        case "running":
            Circle()
                .fill(JazTheme.running)
                .frame(width: 7, height: 7)
                .symbolEffect(.pulse)
                .padding(.top, 7)
        case "error", "failed":
            Circle()
                .fill(JazTheme.danger)
                .frame(width: 7, height: 7)
                .padding(.top, 7)
        default:
            Circle()
                .fill(JazTheme.border)
                .frame(width: 7, height: 7)
                .padding(.top, 7)
                .opacity(0.7)
        }
    }
}

private struct ThreadSearchChip: View {
    var label: String
    var systemImage: String

    var body: some View {
        Label {
            Text(label)
                .lineLimit(1)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
        }
        .font(JazFont.mono(10, weight: .medium))
        .foregroundStyle(JazTheme.ink2)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Capsule().fill(JazTheme.surface2))
    }
}

private struct ThreadSearchInfoRow: View {
    var systemImage: String
    var title: String
    var detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 18, height: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct ThreadSearchSkeletonRows: View {
    var body: some View {
        VStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(JazTheme.surface2.opacity(0.78))
                        .frame(width: CGFloat([180, 230, 160][index]), height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(JazTheme.surface2.opacity(0.52))
                        .frame(width: CGFloat([240, 190, 260][index]), height: 10)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(JazTheme.surface.opacity(0.68))
                )
                .redacted(reason: .placeholder)
            }
        }
        .accessibilityLabel("Searching transcripts")
    }
}

private let threadSearchStartMarker: Character = "\u{1F}"
private let threadSearchEndMarker: Character = "\u{1E}"

private func threadSearchAttributedText(
    _ rawText: String,
    query: String,
    useMarkers: Bool = false
) -> AttributedString {
    var attributed = AttributedString()
    var buffer = ""
    var highlighted = false
    var foundMarker = false

    func appendBuffer() {
        guard !buffer.isEmpty else { return }
        var segment = AttributedString(buffer)
        if highlighted {
            segment.backgroundColor = JazTheme.accentSoft.opacity(0.9)
            segment.foregroundColor = JazTheme.ink
        }
        attributed += segment
        buffer = ""
    }

    if useMarkers {
        for character in rawText {
            if character == threadSearchStartMarker {
                appendBuffer()
                highlighted = true
                foundMarker = true
            } else if character == threadSearchEndMarker {
                appendBuffer()
                highlighted = false
                foundMarker = true
            } else {
                buffer.append(character)
            }
        }
        appendBuffer()
    } else {
        attributed = AttributedString(rawText)
    }

    if useMarkers && foundMarker {
        return attributed
    }

    if attributed.characters.isEmpty {
        attributed = AttributedString(rawText)
    }
    TextFindHighlighter.apply(
        to: &attributed,
        highlight: TextFindHighlight(query: query, active: true, activeOccurrence: nil)
    )
    return attributed
}

private extension ThreadSearchResult {
    var visibleSnippet: String? {
        guard let snippet = snippet?.trimmed, !snippet.isEmpty else { return nil }
        return snippet
    }

    var roleLabel: String? {
        switch role?.trimmed.lowercased() {
        case "user":
            return "user"
        case "assistant":
            return "assistant"
        case let value? where !value.isEmpty:
            return value
        default:
            return nil
        }
    }

    var roleIcon: String {
        switch role?.trimmed.lowercased() {
        case "user":
            return "person"
        case "assistant":
            return "sparkles"
        default:
            return "bubble.left"
        }
    }

    var runtimeLabel: String? {
        guard let runtime = threadRuntime?.trimmed, !runtime.isEmpty else { return nil }
        return runtime
    }

    var accessibilityLabel: String {
        let parts = [
            displayTitle,
            roleLabel,
            visibleSnippet.map { value in
                value
                    .replacingOccurrences(of: String(threadSearchStartMarker), with: "")
                    .replacingOccurrences(of: String(threadSearchEndMarker), with: "")
            },
        ].compactMap { value -> String? in
            let trimmed = value?.trimmed ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return parts.joined(separator: ", ")
    }
}

struct ThreadSearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    var resultCount: Int
    var totalCount: Int
    var placeholder: String

    private var hasQuery: Bool {
        !query.trimmed.isEmpty
    }

    private var showCancel: Bool {
        focused.wrappedValue || hasQuery
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 18, height: 18)

                TextField(placeholder, text: $query)
                    .font(JazFont.ui(15))
                    .foregroundStyle(JazTheme.ink)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused(focused)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if hasQuery {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search text")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Capsule().fill(JazTheme.surface2))
            .overlay(
                Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5)
            )

            if showCancel {
                Button("Cancel") {
                    query = ""
                    focused.wrappedValue = false
                }
                .font(JazFont.ui(15))
                .foregroundStyle(JazTheme.primary)
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .accessibilityLabel("Dismiss search")
            }
        }
        .animation(.easeOut(duration: 0.18), value: showCancel)
        .accessibilityElement(children: .contain)
    }
}

private struct SearchEmptyState: View {
    var query: String
    var onClear: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("No matching threads")
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Try another title, project, model, or agent.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
            Button {
                onClear()
            } label: {
                Text("Clear search")
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

private struct ThreadSectionView: View {
    var section: SessionDisplaySection
    var title: String?
    var selectedID: String?
    var shortcutByID: [String: Int] = [:]
    var canMoveUp = false
    var canMoveDown = false
    var moving = false
    var onSelect: (String) -> Void
    var onNewInProject: (String) -> Void
    var onExpand: () -> Void
    var onMoveProject: (String, ProjectMoveDirection) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                sectionHeader(title)
            }

            VStack(spacing: 2) {
                ForEach(section.items) { item in
                    ThreadRow(
                        item: item,
                        selected: selectedID == item.session.id,
                        shortcutIndex: shortcutByID[item.session.id]
                    ) {
                        onSelect(item.session.id)
                    }
                }
            }

            if section.canExpand {
                Button(action: onExpand) {
                    HStack(spacing: 6) {
                        Text(expandTitle)
                            .font(.system(size: 14, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(JazTheme.ink2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(expandTitle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .tracking(0.6)
            if section.kind == .project, section.total > section.items.count {
                Text("\(section.total)")
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Capsule().fill(JazTheme.surface))
            }
            Spacer(minLength: 8)
            if section.kind == .project {
                Button {
                    onNewInProject(section.key)
                } label: {
                    ProjectHeaderIconLabel(systemImage: "square.and.pencil")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("New chat in \(title)")

                if canMoveUp || canMoveDown || moving {
                    Menu {
                        Button {
                            onMoveProject(section.key, .up)
                        } label: {
                            Label("Move project up", systemImage: "arrow.up")
                        }
                        .disabled(!canMoveUp || moving)

                        Button {
                            onMoveProject(section.key, .down)
                        } label: {
                            Label("Move project down", systemImage: "arrow.down")
                        }
                        .disabled(!canMoveDown || moving)
                    } label: {
                        ProjectHeaderIconLabel(
                            systemImage: moving ? "clock" : "arrow.up.arrow.down",
                            highlighted: moving
                        )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(moving)
                    .accessibilityLabel("Reorder \(title)")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity)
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

private struct ProjectHeaderIconLabel: View {
    var systemImage: String
    var highlighted = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(highlighted ? JazTheme.primary : JazTheme.ink3)
            .frame(width: 40, height: 40)
            .contentShape(Circle())
    }
}

private struct ThreadRow: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var item: SessionListItem
    var selected: Bool
    var shortcutIndex: Int?
    var action: () -> Void

    @State private var busy = false
    @State private var actionError: String?

    var body: some View {
        Button(action: action) {
            rowContent
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .threadKeyboardShortcut(shortcutIndex)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? JazTheme.surface : Color.clear)
        )
        .contextMenu {
            Button {
                Task { await setPinned(!(item.session.pinned == true)) }
            } label: {
                Label(item.session.pinned == true ? "Unpin thread" : "Pin thread", systemImage: item.session.pinned == true ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
                Task { await archive() }
            } label: {
                Label("Archive thread", systemImage: "archivebox")
            }
        }
        .accessibilityLabel(item.session.displayTitle)
        .alert("Thread action failed", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if item.child {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }

            // Mirrors the frontend `RuntimeBadge` with `compact + showLogo`:
            // a 15pt monochrome agent glyph anchored before the title.
            agentBadge

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if showStatusDot {
                        StatusDot(status: item.session.status, error: item.session.error)
                    }
                    Text(item.session.displayTitle)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if item.session.pinned == true {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }

                Text(RelativeTime.string(from: item.session.lastAttentionAt))
                    .font(.system(size: 12))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.ink3)
            } else if let shortcutIndex, horizontalSizeClass != .compact {
                Text("⌘\(shortcutIndex)")
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(Capsule().fill(JazTheme.surface))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var agentBadge: some View {
        let agent = item.session.runtimeRef?.agent ?? ""
        if !agent.isEmpty {
            let visual = AgentCatalog.visual(for: agent)
            Image(systemName: visual.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(JazTheme.ink2)
                .frame(width: 22, height: 22)
        }
    }

    private var showStatusDot: Bool {
        let status = item.session.status.lowercased()
        return status == "running" || status == "error" || status == "failed"
    }

    private func setPinned(_ pinned: Bool) async {
        busy = true
        actionError = await sessionStore.setPinned(sessionID: item.session.id, pinned: pinned)
        busy = false
    }

    private func archive() async {
        busy = true
        let archivedID = item.session.id
        actionError = await sessionStore.archive(sessionID: archivedID)
        busy = false
        if actionError == nil, selected {
            navigation.showNewChat()
        }
    }
}

private extension View {
    @ViewBuilder
    func threadKeyboardShortcut(_ index: Int?) -> some View {
        if let keyEquivalent = KeyEquivalent.threadShortcut(index) {
            keyboardShortcut(keyEquivalent, modifiers: .command)
        } else {
            self
        }
    }
}

private extension KeyEquivalent {
    static func threadShortcut(_ index: Int?) -> KeyEquivalent? {
        guard let index,
              (1...9).contains(index),
              let character = String(index).first
        else { return nil }
        return KeyEquivalent(character)
    }
}
