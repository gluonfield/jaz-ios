import SwiftUI

/// A chat with one bot or a group of them. Both read their thread's history
/// and live events; only what people typed and what bots sent shows.
struct BotChatView: View {
    let botID: String

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation
    @Environment(AppLibraryStore.self) private var library: AppLibraryStore?
    @Environment(BotDictationStore.self) private var dictation: BotDictationStore?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var contentDestination: ThreadContentDestination?
    @State private var showingDetails = false
    @State private var detailsFocusesName = false
    @State private var detailsHero = SheetHero()
    @State private var voiceMode = false
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var nearBottom = true
    @State private var scrollPolicy = TranscriptScrollPolicy()
    @State private var historyWindow = BotChatWindow()
    @State private var messageActions = MessageInteractionState()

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
        .modifier(MessageInteractionHost(
            threadID: botID, state: messageActions, allowsReplies: bot?.isGroup == false,
            onNavigate: { scrollPolicy.stopFollowing() }
        ))
        .navigationTitle(bot?.name ?? "Bot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let bot {
                ToolbarItem(placement: .principal) {
                    Button {
                        openDetails()
                    } label: {
                        HStack(spacing: 6) {
                            BotIcon(bot: bot, size: 22, live: true)
                                .sheetHero(BotDetailsHero.avatar, .source, in: detailsHero)
                            Text(bot.name)
                                .font(JazFont.ui(15, weight: .semibold))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(1)
                                .sheetHero(BotDetailsHero.name, .source, in: detailsHero)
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
        .environment(\.openPluginView, OpenPluginViewAction(sessionID: botID) { contentDestination = .view($0) })
        .environment(\.openPublishedApp, OpenPublishedAppAction(sessionID: botID) { contentDestination = .app($0) })
        .sheet(item: $contentDestination) { destination in
            ThreadContentSheet(sessionID: botID, destination: destination)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingDetails, onDismiss: {
            detailsFocusesName = false
        }) {
            BotDetailsView(botID: botID, focusesName: detailsFocusesName, hero: detailsHero)
        }
        .voiceMode(isPresented: $voiceMode, sessionID: botID, bot: bot)
        .task(id: botID) {
            showingDetails = false
            detailsFocusesName = false
            if navigation.takePendingNaming(for: botID) {
                openDetails(focusingName: true)
            }
            await streams.openThread(botID)
            // Reading back follows the first page at once, so the opening
            // outline holds through both.
            await loadUntilConversation()
            await bots.markSeen(botID)
            consumePendingVoice()
        }
        // Live events keep the bot's threads current while the chat is open;
        // after time away its page may hold none of them, so they load again.
        .task(id: scenePhase == .active ? botID : nil) {
            guard scenePhase == .active, bot?.isGroup != true else { return }
            await bots.loadSideChats(of: botID)
        }
        // The apps a bot published stay in its chat after their calls have
        // left its history, so they are read with it and after time away.
        .task(id: scenePhase == .active ? botID : nil) {
            guard scenePhase == .active else { return }
            await library?.loadApps(savedFrom: botID)
        }
        .task(id: bot?.isGroup) {
            // A group runs no turns itself; who is working comes from the list.
            if bot?.isGroup == true {
                await bots.keepCurrent(every: 2)
            }
        }
        .onChange(of: bot?.unread) { _, unread in
            guard unread == true else { return }
            Task { await bots.markSeen(botID) }
        }
        .onChange(of: navigation.voiceRequestVersion) { _, _ in
            consumePendingVoice()
        }
        .onDisappear {
            streams.disconnectEvents(for: botID)
        }
    }

    private func consumePendingVoice() {
        if navigation.takePendingVoice(for: botID), bot?.isGroup != true, connection?.supportsVoice == true {
            voiceMode = true
        }
    }

    private func transcript(_ bot: Bot) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                GeometryReader { viewport in
                    TranscriptScrollContainer(
                        position: $scrollPosition,
                        isNearBottom: $nearBottom,
                        sizeChangeAnchor: scrollPolicy.sizeChangeAnchor,
                        leadingContentID: historyWindow.firstID,
                        onUserInteraction: { scrollPolicy.stopFollowing() },
                        onUserScrollSettled: { scrollPolicy.userScrollSettled(atBottom: $0) },
                        onTap: dismissKeyboard
                    ) {
                        BotChatLogView(
                            bot: bot,
                            onOpenURL: open,
                            onOpenFile: { contentDestination = .file($0) },
                            onOpenRoutines: { openDetails() },
                            onStarter: { send(bot, text: $0, attachments: []) },
                            onArtifactPrompt: { send(bot, text: $0, attachments: []) },
                            loadsHistoryOnScroll: !scrollPolicy.isFollowing,
                            onBrowseHistory: { scrollPolicy.stopFollowing() },
                            onHistoryWindowChange: { historyWindow = $0 },
                            onReplyJump: { id in
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                        .frame(minHeight: historyWindow.hasEarlier ? viewport.size.height : nil, alignment: .bottom)
                    }
                }

                if historyWindow.isOpening {
                    ThreadOpeningPlaceholder()
                        .transition(.threadOpeningPlaceholder)
                }

                TranscriptScrollToBottomButton(visible: !nearBottom) {
                    scrollPolicy.scrollToBottom(
                        position: &scrollPosition,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
    }

    private var canWrite: Bool {
        connection?.canWriteWorkspace ?? true
    }

    private func composer(_ bot: Bot) -> some View {
        @Bindable var messageActions = messageActions
        return Group {
            if canWrite, let dictation, dictation.records(inChat: bot.id) {
                // Start Dictation is recording to this bot; the composer returns with its draft.
                DictationBar(dictation: dictation) {
                    dictation.send { send(bot, text: $0, attachments: []) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 8)
            } else if canWrite {
                // A message to a working bot steers it, so the composer is given no
                // running turn to queue behind or stop.
                ChatComposer(
                    sessionID: bot.id,
                    fileRoot: nil,
                    messaging: ComposerMessaging(name: bot.name, bots: BotDirectory.mentionCandidates(for: bot, in: bots.bots)),
                    reply: $messageActions.draft,
                    onSend: { text, _, attachments, reply in
                        send(bot, text: text, attachments: attachments, reply: reply)
                    },
                    // A bot can be talked to when voice is enabled on the backend; a group,
                    // which runs no turns of its own, cannot start voice mode.
                    onVoice: (bot.isGroup || connection?.supportsVoice != true) ? nil : { voiceMode = true }
                )
                .id(bot.id)
                .padding(.bottom, 8)
            } else {
                ReadOnlyWorkspaceDock()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }

    private func send(_ bot: Bot, text: String, attachments: [AttachmentUpload], reply: MessageReply? = nil) {
        guard canWrite else { return }
        let browsing = !scrollPolicy.isFollowing
        scrollPolicy.resumeFollowing()
        if bot.isGroup {
            Task { await bots.postToGroup(bot.id, text: text, attachments: attachments) }
        } else {
            // A message to a running bot steers its turn.
            streams.sendMessage(sessionID: bot.id, text: text, planRequested: false, attachments: attachments, reply: reply)
        }
        if browsing {
            scrollPolicy.scrollToBottom(
                position: &scrollPosition,
                reduceMotion: reduceMotion,
                animation: .spring(response: 0.38, dampingFraction: 0.86)
            )
        }
    }

    private func openDetails(focusingName: Bool = false) {
        detailsFocusesName = focusingName
        showingDetails = true
    }

    /// Older backends can return a page of private work. Read back until
    /// there is a visible chat entry; current backends filter these pages.
    private func loadUntilConversation() async {
        for _ in 0..<6 {
            guard let detail = sessionStore.details[botID], detail.hasEarlier else { return }
            let hasConversation = !BotChatBuilder.build(messages: detail.messages, events: detail.events).entries.isEmpty
            if hasConversation { return }
            await sessionStore.loadEarlierMessages(id: botID)
        }
    }

    private func open(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            navigation.open(deepLink)
        } else if let reference = DocumentFileResolver.reference(from: url, relativeTo: nil) {
            contentDestination = .file(reference)
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            contentDestination = .preview(url)
        } else {
            openURL(url)
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
