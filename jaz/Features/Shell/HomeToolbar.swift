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

/// The sidebar apps, archived threads and signing out.
private struct HomeMenu: View {
    @Environment(AppServices.self) private var services
    @Environment(MCPAppStore.self) private var apps
    @Environment(NavigationStore.self) private var navigation

    @State private var showArchivedThreads = false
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
                            appIcon(entry)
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
        } label: {
            Image(systemName: "line.3.horizontal")
        }
        .accessibilityLabel("Open menu")
        .sheet(isPresented: $showArchivedThreads) {
            ArchivedThreadsSheet()
        }
        .sheet(isPresented: $showSystemSettings) {
            SystemSettingsView()
        }
    }

    /// A connected server's sidebar app icon, or its title's initial until the
    /// icon is drawn or when the server publishes none.
    private func appIcon(_ entry: MCPEntrypoint) -> Image {
        if let icon = apps.icons[entry.id] {
            return Image(uiImage: icon)
        }
        let initial = entry.title.prefix(1).lowercased()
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
