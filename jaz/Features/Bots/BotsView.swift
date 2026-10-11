import SwiftUI

/// Bots and groups: pinned ones as tiles, the rest by latest activity.
struct BotsView: View {
    @Environment(BotStore.self) private var bots
    @Environment(NavigationStore.self) private var navigation

    @State private var creatingGroup = false
    @State private var creatingBot = false
    @State private var renaming: Bot?
    @State private var renameText = ""
    @State private var deleting: Bot?

    var body: some View {
        content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Bots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(action: newBot) {
                            Label("New bot", systemImage: "plus")
                        }
                        Button {
                            creatingGroup = true
                        } label: {
                            Label("New group chat", systemImage: "person.2")
                        }
                        .disabled(bots.bots.filter { !$0.isGroup }.count < 2)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(creatingBot)
                    .accessibilityLabel("New bot or group")
                }
            }
            .task {
                await bots.refresh()
            }
            .sheet(isPresented: $creatingGroup) {
                NewBotGroupSheet { group in
                    navigation.showBot(group.id)
                }
            }
            .alert(
                "Rename",
                isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                presenting: renaming
            ) { bot in
                TextField("Name", text: $renameText)
                Button("Save") {
                    let name = renameText
                    Task { await bots.rename(bot.id, to: name) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                deleting.map { "Delete \($0.name)?" } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { bot in
                Button("Delete", role: .destructive) {
                    Task { _ = await bots.delete(bot.id) }
                }
            } message: { bot in
                if !bot.isGroup {
                    Text("Its routines stop.")
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if bots.bots.isEmpty {
            if !bots.hasLoaded, let error = bots.error {
                ErrorNotice(message: "Couldn't load bots", context: error)
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if !bots.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyState
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    let pinned = bots.pinned
                    if !pinned.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 4)], spacing: 4) {
                            ForEach(pinned) { bot in
                                tile(bot)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(bots.unpinned) { bot in
                            row(bot)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .shimmerRefreshable {
                await bots.refresh()
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            HStack(spacing: -6) {
                BotFace(avatar: BotAvatar(shape: .blob, color: .teal), size: 44)
                BotFace(avatar: BotAvatar(shape: .squircle, color: .amber), size: 44)
                BotFace(avatar: BotAvatar(shape: .drop, color: .purple), size: 44)
            }
            Text("Bots keep working on their own, on your schedule.")
                .font(JazFont.ui(15))
                .foregroundStyle(JazTheme.ink2)
                .multilineTextAlignment(.center)
            Button(action: newBot) {
                Label("New bot", systemImage: "plus")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(JazTheme.primary))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(creatingBot)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ bot: Bot) -> some View {
        Button {
            navigation.showBot(bot.id)
        } label: {
            HStack(spacing: 12) {
                BotIcon(avatars: bots.avatars(for: bot), size: 40, working: bot.isWorking, badge: BotIcon.Badge(bot))
                VStack(alignment: .leading, spacing: 2) {
                    Text(bot.name)
                        .font(JazFont.ui(16, weight: bot.unread ? .semibold : .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                    if let preview = bot.preview, !preview.isEmpty {
                        Text(BotDirectory.plainPreview(preview))
                            .font(JazFont.ui(14))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(BotRowButtonStyle())
        .contextMenu {
            menu(bot)
        }
        .accessibilityLabel(accessibilityLabel(bot))
    }

    private func tile(_ bot: Bot) -> some View {
        Button {
            navigation.showBot(bot.id)
        } label: {
            VStack(spacing: 6) {
                BotIcon(avatars: bots.avatars(for: bot), size: 48, working: bot.isWorking, badge: BotIcon.Badge(bot))
                Text(bot.name)
                    .font(JazFont.ui(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .contextMenu {
            menu(bot)
        }
        .accessibilityLabel(accessibilityLabel(bot))
    }

    @ViewBuilder
    private func menu(_ bot: Bot) -> some View {
        Button {
            Task { await bots.setPinned(bot.id, pinned: bot.pinned == nil) }
        } label: {
            Label(bot.pinned == nil ? "Pin" : "Unpin", systemImage: bot.pinned == nil ? "pin" : "pin.slash")
        }
        Button {
            renameText = bot.name
            renaming = bot
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button(role: .destructive) {
            deleting = bot
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func accessibilityLabel(_ bot: Bot) -> String {
        var parts = [bot.name]
        if bot.isWorking {
            parts.append("working")
        } else if bot.status == "error" {
            parts.append("failed")
        } else if bot.unread {
            parts.append("unread reply")
        }
        if let preview = bot.preview, !preview.isEmpty {
            parts.append(BotDirectory.plainPreview(preview))
        }
        return parts.joined(separator: ", ")
    }

    private func newBot() {
        creatingBot = true
        Task {
            if let bot = await bots.createBot() {
                navigation.showBot(bot.id, naming: true)
            }
            creatingBot = false
        }
    }
}

private struct BotRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? JazTheme.surface : Color.clear)
    }
}
