import SwiftUI

struct AppShellView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(AppLibraryStore.self) private var library
    @Environment(SessionStore.self) private var sessionStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(BotStore.self) private var bots
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactShell
            } else {
                splitShell
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if services.sharedPhotos.hasPhotos, connection.canWriteWorkspace, !isNewChatOpen {
                Button {
                    navigation.showNewChat()
                } label: {
                    Label("Add shared photos to a new chat", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(JazTheme.surface)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            try? services.sharedPhotos.refresh(in: SharedPhotoInbox.root())
            await library.refreshWidgets(installation: services.system.currentInstallationID)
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
        .task(id: connection.capabilities) {
            async let projectsRefresh: Void = projectStore.refresh()
            async let apps: Void = library.refresh()
            async let execution: Void = cloudWorkspace.refreshExecutionContext()
            _ = await (projectsRefresh, apps, execution)
        }
        .task {
            await sessionStore.loadMetadata()
        }
        .task {
            await apps.refresh()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await plugins.refresh()
        }
        .task(id: bots.anyWorking) {
            await bots.keepCurrent(every: bots.anyWorking ? 3 : 15)
        }
        .task(id: connection.supportsFeed) {
            guard connection.supportsFeed else { return }
            await feedStore.refresh()
            await feedStore.pollUntilCancelled()
        }
        .task(id: navigation.selectedSessionID) {
            guard let sessionID = navigation.selectedSessionID, !isBotChat(sessionID) else { return }
            _ = await feedStore.markSeen(sessionID: sessionID)
        }
    }

    private var isNewChatOpen: Bool {
        if case .newChat = navigation.route { return true }
        return false
    }

    /// A regular width lists in the sidebar and opens beside it. The Artifacts
    /// library is a list too, so it alone stacks above the sidebar's root.
    private var splitShell: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            stack(above: sidebarPages)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            Group {
                if navigation.route == .appLibrary {
                    SelectionNotice(icon: Image(systemName: "square.grid.2x2"), title: "Select an artifact")
                } else if navigation.route == .projects {
                    SelectionNotice(icon: Image(systemName: "folder"), title: "Select a project")
                } else {
                    detail(for: navigation.route)
                }
            }
            .background(JazTheme.bg)
        }
    }

    /// A compact width stacks every open page above the root.
    private var compactShell: some View {
        stack(above: Binding {
            navigation.path
        } set: { pages in
            navigation.route = pages.last
        })
    }

    /// The root with the pages open above it; going back sets what is left.
    private func stack(above pages: Binding<[NavigationStore.Route]>) -> some View {
        NavigationStack(path: pages) {
            home
                .background(JazTheme.bg)
                .navigationDestination(for: NavigationStore.Route.self) { route in
                    detail(for: route)
                        .background(JazTheme.bg)
                }
        }
    }

    /// The Artifacts library or Projects list, while open, as the one page above the sidebar's root.
    private var sidebarPages: Binding<[NavigationStore.Route]> {
        Binding {
            switch navigation.path.first {
            case .appLibrary:
                return [.appLibrary]
            case .projects:
                return [.projects]
            default:
                return []
            }
        } set: { pages in
            if pages.isEmpty, navigation.path.first == .appLibrary || navigation.path.first == .projects {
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

    private func isBotChat(_ id: String) -> Bool {
        bots.bot(id) != nil || sessionStore.details[id]?.session.isBotChat == true
    }

    @ViewBuilder
    private func detail(for route: NavigationStore.Route?) -> some View {
        switch route {
        case .feed:
            FeedView()
        case .allThreads:
            AllThreadsView()
        case .projects:
            ProjectsListView()
        case let .project(id):
            ProjectDetailView(projectID: id)
                .id(id)
        case let .newChat(projectPath):
            NewChatView(initialProjectPath: projectPath, sharedPhotos: services.sharedPhotos)
                .id(connection.cacheScopeKey)
        case let .session(id) where !isBotChat(id):
            ChatView(sessionID: id)
        case .appLibrary:
            AppLibraryView()
        case let .publishedApp(id):
            PublishedAppView(appID: id)
        case let .app(serverID, tool):
            MCPAppView(serverID: serverID, tool: tool)
        case let .plugin(name):
            // A page's state belongs to its plugin.
            PluginPageView(name: name)
                .id(name)
        case let .bot(id), let .session(id):
            // A chat's state belongs to its bot; another bot gets a fresh one.
            BotChatView(botID: id)
                .id(id)
        case nil:
            EmptySelectionView(home: navigation.home)
        }
    }
}

/// A detail pane with nothing open, naming what the sidebar offers.
private struct SelectionNotice<Extra: View>: View {
    var icon: Image
    var title: String
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: 14) {
            icon
                .font(.jazSystem(28, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text(title)
                .font(JazFont.ui(16, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            extra
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SelectionNotice where Extra == EmptyView {
    init(icon: Image, title: String) {
        self.init(icon: icon, title: title) { EmptyView() }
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
            SelectionNotice(icon: Image(uiImage: BotsGlyph.image), title: "Select a bot")
        case .chats:
            threads
        }
    }

    private var threads: some View {
        SelectionNotice(icon: Image(systemName: "bubble.left.and.text.bubble.right"), title: "Select a thread") {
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
    }
}
