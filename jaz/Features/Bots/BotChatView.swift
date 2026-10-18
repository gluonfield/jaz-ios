import SwiftUI

/// A chat with one bot or a group of them. Both read their thread's history
/// and live events; only what people typed and what bots sent shows.
struct BotChatView: View {
    let botID: String

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.openURL) private var openURL

    @State private var showingDetails = false
    @State private var detailsFocusesName = false
    /// The bot was created to open this chat.
    @State private var newBot = false
    @State private var voiceMode = false
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var nearBottom = true
    @State private var scrollPolicy = TranscriptScrollPolicy()

    private var bot: Bot? {
        bots.bot(botID)
    }

    var body: some View {
        Group {
            if let bot {
                VStack(spacing: 0) {
                    transcript(bot)
                    composer(bot)
                }
            } else if bots.hasLoaded {
                TranscriptStatusLabel(text: "This bot was deleted")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(JazTheme.bg)
        .navigationTitle(bot?.name ?? "Bot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let bot {
                ToolbarItem(placement: .principal) {
                    Button {
                        openDetails()
                    } label: {
                        HStack(spacing: 6) {
                            BotIcon(bot: bot, size: 22)
                            Text(bot.name)
                                .font(JazFont.ui(15, weight: .semibold))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(1)
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 10)
                        .frame(height: 32)
                        .background(Capsule().fill(JazTheme.surface))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel("\(bot.name) details")
                }
            }
        }
        .sheet(isPresented: $showingDetails) {
            BotDetailsView(botID: botID, focusesName: detailsFocusesName)
        }
        .fullScreenCover(isPresented: $voiceMode, onDismiss: {
            Task {
                await sessionStore.loadThread(id: botID)
                streams.subscribeEvents(for: botID, afterSeq: sessionStore.details[botID]?.latestEventSeq)
            }
        }) {
            VoiceModeView(sessionID: botID, bot: bot) {
                voiceMode = false
            }
        }
        .task(id: botID) {
            scrollPolicy.reset()
            if navigation.takePendingNaming(for: botID) {
                newBot = true
                openDetails(focusingName: true)
            }
            await sessionStore.loadThread(id: botID)
            streams.subscribeEvents(for: botID, afterSeq: sessionStore.details[botID]?.latestEventSeq)
            await bots.markSeen(botID)
            await loadUntilConversation()
        }
        .task(id: bot?.isGroup) {
            // A group runs no turns itself; who is working comes from the list.
            if bot?.isGroup == true {
                await bots.pollOpenChatUntilCancelled()
            }
        }
        .onChange(of: bot?.unread) { _, unread in
            guard unread == true else { return }
            Task { await bots.markSeen(botID) }
        }
        .onChange(of: botID) { previous, _ in
            streams.disconnectEvents(for: previous)
        }
        .onDisappear {
            streams.disconnectEvents(for: botID)
        }
    }

    private func transcript(_ bot: Bot) -> some View {
        TranscriptScrollContainer(
            position: $scrollPosition,
            isNearBottom: $nearBottom,
            sizeChangeAnchor: scrollPolicy.sizeChangeAnchor,
            onUserInteraction: { scrollPolicy.stopFollowing() },
            onUserScrollSettled: { scrollPolicy.userScrollSettled(atBottom: $0) },
            onTap: dismissKeyboard
        ) {
            BotChatLogView(
                bot: bot,
                newBot: newBot || navigation.isNamingPending(bot.id),
                onOpenURL: open,
                onOpenRoutines: { openDetails() },
                onStarter: { send(bot, text: $0, attachments: []) }
            )
            .id(bot.id)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }

    private func composer(_ bot: Bot) -> some View {
        let detail = sessionStore.details[bot.id]
        return ChatComposer(
            sessionID: bot.id,
            fileRoot: nil,
            running: ChatRunPolicy.current(sessionID: bot.id, session: detail?.session, detail: detail, streams: streams).showsCurrentWork,
            stopping: streams.isCancelling(sessionID: bot.id),
            messaging: ComposerMessaging(name: bot.name, bots: BotDirectory.mentionCandidates(for: bot, in: bots.bots)),
            onSend: { text, _, attachments in
                send(bot, text: text, attachments: attachments)
            },
            // A bot can be talked to; a group, which runs no turns of its
            // own, cannot.
            onVoice: bot.isGroup ? nil : { voiceMode = true },
            onCancel: {
                Task { await streams.cancel(sessionID: bot.id) }
            }
        )
        .id(bot.id)
        .padding(.bottom, 8)
    }

    private func send(_ bot: Bot, text: String, attachments: [AttachmentUpload]) {
        scrollPolicy.resumeFollowing()
        if bot.isGroup {
            Task { await bots.postToGroup(bot.id, text: text, attachments: attachments) }
        } else {
            // A message to a running bot steers its turn.
            streams.sendMessage(sessionID: bot.id, text: text, planRequested: false, attachments: attachments)
        }
    }

    private func openDetails(focusingName: Bool = false) {
        detailsFocusesName = focusingName
        showingDetails = true
    }

    /// The latest page can hold only a bot's private work; read back until
    /// the chat has something to show, as the desktop does.
    private func loadUntilConversation() async {
        for _ in 0..<6 {
            guard let detail = sessionStore.details[botID], detail.hasEarlier else { return }
            let hasConversation = detail.messages.contains { $0.role == "user" } ||
                detail.events.contains(where: BotChatBuilder.opensTurn)
            if hasConversation { return }
            await sessionStore.loadEarlierMessages(id: botID)
        }
    }

    private func open(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            navigation.open(deepLink)
        } else {
            openURL(url)
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
