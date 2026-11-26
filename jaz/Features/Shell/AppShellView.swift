import SwiftUI

struct AppShellView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(BotStore.self) private var bots
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var compactPath: [NavigationStore.Route] = []
    @State private var botDetailsHero = BotDetailsHeroCoordinator()

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactShell
            } else {
                splitShell
            }
        }
        .environment(botDetailsHero)
        .botDetailsHeroHost(coordinator: botDetailsHero)
        .onChange(of: navigation.route) { _, route in
            guard let presented = botDetailsHero.presentedBotID else { return }
            if route != .bot(presented) {
                botDetailsHero.dismissImmediately()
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
            if connection.isCloud {
                await cloudWorkspace.refreshAll()
            } else if navigation.home == .boards {
                navigation.showHome(.chats)
            }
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
            home
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
                .background(JazTheme.bg)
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
            syncCompactPath(to: navigation.route)
        }
        .onChange(of: navigation.route) { _, route in
            syncCompactPath(to: route)
        }
        .onChange(of: compactPath) { _, path in
            let route = path.last
            if navigation.route != route {
                navigation.route = route
            }
        }
    }

    /// The root: the person's chats, bots, or Cloud boards, as they last chose.
    @ViewBuilder
    private var home: some View {
        switch navigation.home {
        case .chats:
            ThreadListView()
        case .bots:
            BotsView()
        case .boards:
            if connection.supportsBoards {
                BoardsView()
            } else {
                ThreadListView()
            }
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
        case let .board(id):
            BoardDetailView(boardID: id)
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

    private func syncCompactPath(to route: NavigationStore.Route?) {
        let next = route.map { [$0] } ?? []
        if compactPath != next {
            compactPath = next
        }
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
        case .boards:
            VStack(spacing: 14) {
                Image(systemName: "rectangle.3.group")
                    .font(.jazSystem(28, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("Select a board")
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
