import SwiftUI

/// The root's left side, the same in Chats and Bots: the menu and the feed.
struct HomeLeadingToolbar: ToolbarContent {
    @Environment(ConnectionStore.self) private var connection

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HomeMenu()
        }
        if connection.supportsFeed {
            ToolbarItem(placement: .topBarLeading) {
                HomeFeedButton()
            }
        }
    }
}

/// The root's last item on the right: the switch between Chats and Bots.
struct HomeSwitchToolbarItem: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HomeSwitchButton()
        }
    }
}

/// Switches the root between the person's chats and their bots. In Chats it
/// carries a dot while a bot has an unread reply.
private struct HomeSwitchButton: View {
    @Environment(NavigationStore.self) private var navigation
    @Environment(BotStore.self) private var bots

    var body: some View {
        let showsBots = navigation.home == .chats
        Button {
            navigation.showHome(showsBots ? .bots : .chats)
        } label: {
            Group {
                if showsBots {
                    Image(uiImage: BotsGlyph.image)
                } else {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsBots && bots.hasUnread {
                    Circle()
                        .fill(JazTheme.primary)
                        .frame(width: 7, height: 7)
                        .offset(x: 4, y: -3)
                }
            }
        }
        .accessibilityLabel(showsBots ? "Show bots" : "Show chats")
        .accessibilityValue(showsBots && bots.hasUnread ? "Unread bot replies" : "")
    }
}

/// The Artifacts library, sidebar apps, plugin pages, archived threads and
/// signing out.
private struct HomeMenu: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore: ProjectStore?
    @Environment(AppLibraryStore.self) private var library
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(NavigationStore.self) private var navigation

    @State private var showPlugins = false
    @State private var pluginPath: [String] = []
    @State private var showArchivedThreads = false
    @State private var showServers = false
    @State private var showSystemSettings = false
    @State private var showTranscriptionSettings = false

    var body: some View {
        Menu {
            Section {
                if projectStore?.supportsCanonicalProjects ?? true {
                    Button {
                        navigation.showProjects()
                    } label: {
                        Label("Projects", systemImage: "folder")
                    }
                }
                if library.isAvailable {
                    Button {
                        navigation.showAppLibrary()
                    } label: {
                        Label("Artifacts", systemImage: "square.grid.2x2")
                    }
                }
                Button {
                    pluginPath = []
                    showPlugins = true
                } label: {
                    Label("Plugins", systemImage: "puzzlepiece")
                }
                ForEach(apps.sidebarApps) { entry in
                    Button {
                        navigation.showApp(entry)
                    } label: {
                        Label {
                            Text(entry.title)
                        } icon: {
                            icon(apps.icons[entry.id], title: entry.title)
                        }
                    }
                }
                ForEach(plugins.pages) { plugin in
                    Button {
                        navigation.showPlugin(plugin.name)
                    } label: {
                        Label {
                            Text(plugin.displayName)
                        } icon: {
                            icon(plugins.icons[plugin.id], title: plugin.displayName)
                        }
                    }
                }
            }

            Button {
                showArchivedThreads = true
            } label: {
                Label("Archived Threads", systemImage: "archivebox")
            }

            Divider()

            Section(connection.workspaceDisplayName) {
                Button {
                    showServers = true
                } label: {
                    Label(
                        connection.isCloud ? "Workspace" : "Server",
                        systemImage: connection.isCloud ? "cloud" : "server.rack"
                    )
                }

                Button {
                    showSystemSettings = true
                } label: {
                    Label("Notifications & Controls", systemImage: "bell")
                }

                Button {
                    showTranscriptionSettings = true
                } label: {
                    Label("Transcription", systemImage: "mic")
                }

                Button(role: .destructive) {
                    services.signOut()
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
        }
        .accessibilityLabel("Open menu")
        .sheet(isPresented: $showPlugins) {
            PluginMarketplace(path: $pluginPath)
        }
        .sheet(isPresented: $showArchivedThreads) {
            ArchivedThreadsSheet()
        }
        .sheet(isPresented: $showServers) {
            ServersSheet()
        }
        .sheet(isPresented: $showSystemSettings) {
            SystemSettingsView()
        }
        .sheet(isPresented: $showTranscriptionSettings) {
            TranscriptionSettingsView()
        }
    }

    /// A sidebar app's or plugin's icon, or its title's initial until the icon
    /// is drawn or when it publishes none.
    private func icon(_ drawn: UIImage?, title: String) -> Image {
        if let drawn {
            return Image(uiImage: drawn)
        }
        let initial = title.prefix(1).lowercased()
        let letter = initial.count == 1 && initial >= "a" && initial <= "z"
        return Image(systemName: letter ? "\(initial).square" : "square.grid.2x2")
    }
}

/// The feed, with how many threads wait in it.
private struct HomeFeedButton: View {
    @Environment(FeedStore.self) private var feedStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let count = feedStore.items.count
        Button {
            navigation.showFeed()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "bell")
                    .font(.jazSystem(16, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 40)

                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(JazFont.mono(8, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(JazTheme.primary))
                        .offset(x: -2, y: 5)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 46, height: 40)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(count > 0 ? "Open feed, \(count) unread \(count == 1 ? "thread" : "threads")" : "Open feed")
    }
}
