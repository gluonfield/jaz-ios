import SwiftUI

struct AppShellView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(AppLibraryStore.self) private var library
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(BotStore.self) private var bots
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var compactPath: [NavigationStore.Route] = []

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactShell
            } else {
                splitShell
            }
        }
        .task {
            await sessionStore.refreshSessions()
            if horizontalSizeClass != .compact,
               navigation.home == .chats,
               navigation.route == nil,
               let first = sessionStore.sessionItems.first {
                navigation.selectSession(first.session.id)
            }
            await sessionStore.pollSessionsUntilCancelled()
        }
        .task(id: "\(connection.baseURL):\(connection.isCloud)") {
            async let spaces: Void = cloudWorkspace.refreshSpaces()
            async let apps: Void = library.refresh()
            _ = await (spaces, apps)
        }
        .task {
            await sessionStore.loadMetadata()
        }
        .task {
            await apps.refresh()
        }
        .task {
            await plugins.refresh()
        }
        .task(id: bots.anyWorking) {
            await bots.keepCurrent(every: bots.anyWorking ? 3 : 15)
        }
        .task {
            await feedStore.refresh()
            await feedStore.pollUntilCancelled()
        }
        .task(id: navigation.selectedSessionID) {
            let sessionID = navigation.selectedSessionID
            guard let sessionID else { return }
            _ = await feedStore.markSeen(sessionID: sessionID)
        }
    }

    private var splitShell: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            // The Apps library lists in the sidebar, beside the app it opens.
            NavigationStack(path: sidebarPath) {
                home
                    .background(JazTheme.bg)
                    .navigationDestination(for: NavigationStore.Route.self) { _ in
                        AppLibraryView()
                            .background(JazTheme.bg)
                    }
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            detail(for: navigation.route)
                .background(JazTheme.bg)
        }
    }

    private var compactShell: some View {
        NavigationStack(path: $compactPath) {
            home
                .background(JazTheme.bg)
                .navigationDestination(for: NavigationStore.Route.self) { route in
                    detail(for: route)
                        .background(JazTheme.bg)
                }
        }
        .onAppear {
            compactPath = navigation.path
        }
        .onChange(of: navigation.path) { _, path in
            if compactPath != path {
                compactPath = path
            }
        }
        .onChange(of: compactPath) { _, path in
            if navigation.path != path {
                navigation.route = path.last
            }
        }
    }

    /// The sidebar's pages above the root: the Apps library while it is open.
    private var sidebarPath: Binding<[NavigationStore.Route]> {
        Binding {
            navigation.path.first == .appLibrary ? [.appLibrary] : []
        } set: { path in
            if path.isEmpty, navigation.path.first == .appLibrary {
                navigation.route = nil
            }
        }
    }

    /// The root: the person's chats or bots, as they last chose.
    @ViewBuilder
    private var home: some View {
        switch navigation.home {
        case .chats:
            ThreadListView()
        case .bots:
            BotsView()
        }
    }

    @ViewBuilder
    private func detail(for route: NavigationStore.Route?) -> some View {
        switch route {
        case .feed:
            FeedView()
        case .allThreads:
            AllThreadsView()
        case let .newChat(projectPath):
            NewChatView(initialProjectPath: projectPath)
        case let .session(id):
            ChatView(sessionID: id)
        case .appLibrary:
            if horizontalSizeClass == .compact {
                AppLibraryView()
            } else {
                AppSelectionPlaceholder()
            }
        case let .publishedApp(id):
            PublishedAppView(appID: id)
        case let .app(serverID, tool):
            MCPAppView(serverID: serverID, tool: tool)
        case let .plugin(name):
            // A page's state belongs to its plugin.
            PluginPageView(name: name)
                .id(name)
        case let .bot(id):
            // A chat's state belongs to its bot; another bot gets a fresh one.
            BotChatView(botID: id)
                .id(id)
        case nil:
            EmptySelectionView(home: navigation.home)
        }
    }
}

/// The detail pane beside the Apps library with no app open yet.
private struct AppSelectionPlaceholder: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.jazSystem(28, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("Select an app")
                .font(JazFont.ui(16, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The detail pane with nothing open: a bot to pick in Bots, a thread to
/// pick or start in Chats.
private struct EmptySelectionView: View {
    var home: NavigationStore.Home

    @Environment(ConnectionStore.self) private var connection
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        switch home {
        case .bots:
            VStack(spacing: 14) {
                Image(uiImage: BotsGlyph.image)
                    .foregroundStyle(JazTheme.ink3)
                Text("Select a bot")
                    .font(JazFont.ui(16, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .chats:
            threads
        }
    }

    private var threads: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.jazSystem(28, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("Select a thread")
                .font(JazFont.ui(16, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(connection.canWriteWorkspace
                 ? "Open an existing conversation or start a new one."
                 : "Open an existing conversation.")
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
            if connection.canWriteWorkspace {
                Button {
                    navigation.showNewChat()
                } label: {
                    Label("Start new chat", systemImage: "plus")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
