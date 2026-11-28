import SwiftUI

/// The root's left side, the same in Chats and Bots: the menu and the feed.
struct HomeLeadingToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HomeMenu()
        }
        ToolbarItem(placement: .topBarLeading) {
            HomeFeedButton()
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

/// Switches the root between Chats, Bots and, where the server has a
/// library, Apps. Carries an unread dot while a bot has an unread reply.
private struct HomeSwitchButton: View {
    @Environment(AppLibraryStore.self) private var library
    @Environment(NavigationStore.self) private var navigation
    @Environment(BotStore.self) private var bots

    var body: some View {
        if library.isAvailable {
            Menu {
                destinationButton(.chats, title: "Chats", systemImage: "bubble.left.and.bubble.right")
                destinationButton(.bots, title: bots.hasUnread ? "Bots · Unread" : "Bots", systemImage: "face.smiling")
                destinationButton(.apps, title: "Apps", systemImage: "square.grid.2x2")
            } label: {
                unreadDot(on: Image(systemName: "square.grid.2x2"), active: navigation.home != .bots && bots.hasUnread)
            }
            .accessibilityLabel("Switch section")
            .accessibilityValue(navigation.home.rawValue.capitalized)
        } else {
            let showsBots = navigation.home == .chats
            Button {
                navigation.showHome(showsBots ? .bots : .chats)
            } label: {
                unreadDot(
                    on: Group {
                        if showsBots {
                            Image(uiImage: BotsGlyph.image)
                        } else {
                            Image(systemName: "bubble.left.and.bubble.right")
                        }
                    },
                    active: showsBots && bots.hasUnread
                )
            }
            .accessibilityLabel(showsBots ? "Show bots" : "Show chats")
            .accessibilityValue(showsBots && bots.hasUnread ? "Unread bot replies" : "")
        }
    }

    private func unreadDot<Content: View>(on content: Content, active: Bool) -> some View {
        content.overlay(alignment: .topTrailing) {
            if active {
                Circle()
                    .fill(JazTheme.primary)
                    .frame(width: 7, height: 7)
                    .offset(x: 4, y: -3)
            }
        }
    }

    private func destinationButton(_ target: NavigationStore.Home, title: String, systemImage: String) -> some View {
        Button {
            navigation.showHome(target)
        } label: {
            if navigation.home == target {
                Label(title, systemImage: "checkmark")
            } else {
                Label(title, systemImage: systemImage)
            }
        }
    }
}

/// The sidebar apps, plugin pages, archived threads and signing out.
private struct HomeMenu: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(MCPAppStore.self) private var apps
    @Environment(PluginStore.self) private var plugins
    @Environment(NavigationStore.self) private var navigation

    @State private var showArchivedThreads = false
    @State private var showServers = false
    @State private var showSystemSettings = false

    var body: some View {
        Menu {
            Section {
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
        .sheet(isPresented: $showArchivedThreads) {
            ArchivedThreadsSheet()
        }
        .sheet(isPresented: $showServers) {
            ServersSheet()
        }
        .sheet(isPresented: $showSystemSettings) {
            SystemSettingsView()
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
