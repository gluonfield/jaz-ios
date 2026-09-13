import SwiftUI

/// One-based 1–9 keyboard shortcut map for the first visible threads.
func threadShortcutMap(for items: [SessionListItem]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
        (item.session.id, offset + 1)
    })
}

private struct FeedToolbarButton: View {
    var count: Int

    var body: some View {
        Image(systemName: "bell")
            .font(.jazSystem(16, weight: .semibold))
            .foregroundStyle(JazTheme.ink)
            .frame(width: 44, height: 40)
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(JazFont.mono(8, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(JazTheme.primary))
                        .padding(.top, 1)
                        .padding(.trailing, 1)
                        .accessibilityHidden(true)
                }
            }
        .contentShape(Rectangle())
    }
}

struct ThreadListView: View {
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(NavigationStore.self) private var navigation

    @State private var expandedSections: Set<String> = []
    @State private var showArchivedThreads = false
    @State private var searchQuery = ""
    @AppStorage("threadsSortByProject") private var sortByProject = true

    private var trimmedQuery: String { searchQuery.trimmed }
    private var searching: Bool { !trimmedQuery.isEmpty }

    var body: some View {
        ZStack {
            content
        }
            .shimmerRefreshable {
                await sessionStore.refreshSessions()
                await feedStore.refresh()
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { threadListToolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ThreadSearchDock(query: $searchQuery) {
                    navigation.showNewChat()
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
        .sheet(isPresented: $showArchivedThreads) {
            ArchivedThreadsSheet()
        }
    }


    @ToolbarContentBuilder
    private var threadListToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button {
                    showArchivedThreads = true
                } label: {
                    Label("Archived Threads", systemImage: "archivebox")
                }

                Divider()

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
        ToolbarItem(placement: .topBarLeading) {
            Button {
                navigation.showFeed()
            } label: {
                FeedToolbarButton(count: feedStore.items.count)
            }
            .accessibilityLabel(feedAccessibilityLabel)
        }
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

    private var feedAccessibilityLabel: String {
        let count = feedStore.items.count
        guard count > 0 else { return "Open feed" }
        return "Open feed, \(count) unread \(count == 1 ? "thread" : "threads")"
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
        } else if sessionStore.sessionItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left")
                    .font(.jazSystem(24, weight: .medium))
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
        } else if sortByProject {
            ScrollView {
                let sections = displaySections
                let shortcutByID = threadShortcutMap(for: sections.flatMap(\.items))
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        ThreadSectionView(
                            section: section,
                            title: title(for: section),
                            selectedID: navigation.selectedSessionID,
                            shortcutByID: shortcutByID,
                            onSelect: { navigation.selectSession($0) },
                            onExpand: {
                                if section.kind == .ungrouped {
                                    navigation.showAllThreads()
                                } else {
                                    expandedSections.insert(section.key)
                                }
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            ScrollView {
                // No outer horizontal padding: ThreadRow already insets its content
                // 14pt, so this matches the grouped rows' left alignment exactly.
                let items = sessionStore.sessionItems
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
                ThreadRowList(items: searchListItems)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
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
            expandedKeys: expandedSections
        )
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
    var section: SessionDisplaySection
    var title: String?
    var selectedID: String?
    var shortcutByID: [String: Int] = [:]
    var onSelect: (String) -> Void
    var onExpand: () -> Void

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
                            .font(.jazSystem(14, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.jazSystem(10, weight: .bold))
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
                .font(.jazSystem(11, weight: .semibold))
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

/// Flat list of thread rows shared by the ungrouped list, search results, and
/// the All-threads view — they differ only in their outer scroll/padding/frame.
private struct ThreadRowList: View {
    @Environment(NavigationStore.self) private var navigation
    var items: [SessionListItem]
    var shortcuts: [String: Int] = [:]
    var showsPinIcon = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(items) { item in
                ThreadRow(
                    item: item,
                    selected: navigation.selectedSessionID == item.session.id,
                    shortcutIndex: shortcuts[item.session.id],
                    showsPinIcon: showsPinIcon
                ) {
                    navigation.selectSession(item.session.id)
                }
            }
        }
    }
}

private struct ThreadRow: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var item: SessionListItem
    var selected: Bool
    var shortcutIndex: Int?
    var showsPinIcon = false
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
            Button {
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
                    .font(.jazSystem(11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if showStatusDot {
                        StatusDot(
                            status: item.session.status,
                            error: item.session.error,
                            updatedAt: item.session.updatedAt,
                            lastActivityAt: item.session.lastAttentionAt
                        )
                    }
                    if showsPinIcon, item.session.pinned == true {
                        Image(systemName: "pin.fill")
                            .font(.jazSystem(10, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                            .accessibilityLabel("Pinned")
                    }
                    if item.session.unread == true {
                        Circle()
                            .fill(JazTheme.primary)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Unread")
                    }
                    Text(item.session.displayTitle)
                        .font(.jazSystem(16, weight: .regular))
                        .foregroundStyle(JazTheme.ink)
                        .liveShimmer(active: busy)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Text(RelativeTime.string(from: item.session.lastAttentionAt, suffix: true))
                    .font(.jazSystem(12))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            if let shortcutIndex, horizontalSizeClass != .compact {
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

    private var showStatusDot: Bool {
        let status = item.session.status.trimmed.lowercased()
        if status == "error" || status == "failed" {
            return true
        }
        guard status == "running" else { return false }
        let signal = SessionLiveness.signal(
            running: true,
            updatedAt: item.session.updatedAt,
            lastActivityAt: item.session.lastAttentionAt
        )
        return signal.countsAsCurrentWork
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

private struct ThreadSearchDock: View {
    @Binding var query: String
    let onNewChat: () -> Void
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
            } else {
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
