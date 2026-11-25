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
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var detailsTransition

    @State private var contentDestination: ThreadContentDestination?
    @State private var showingDetails = false
    @State private var detailsFocusesName = false
    @State private var voiceMode = false
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var nearBottom = true
    @State private var scrollPolicy = TranscriptScrollPolicy()
    @State private var historyWindow = BotChatWindow()

    private var bot: Bot? {
        bots.bot(botID)
    }

    private var detailsTransitionSourceID: String {
        BotDetailsTransition.sourceID(for: botID)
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
                    .matchedTransitionSource(id: detailsTransitionSourceID, in: detailsTransition) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
        }
        .sheet(item: $contentDestination) { destination in
            ThreadContentSheet(sessionID: botID, destination: destination)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingDetails, onDismiss: {
            detailsFocusesName = false
        }) {
            BotDetailsView(botID: botID, focusesName: detailsFocusesName)
                .botDetailsTransition(
                    sourceID: detailsTransitionSourceID,
                    in: detailsTransition,
                    reduceMotion: reduceMotion
                )
        }
        .voiceMode(isPresented: $voiceMode, sessionID: botID, bot: bot)
        .task(id: botID) {
            showingDetails = false
            detailsFocusesName = false
            nearBottom = true
            scrollPosition = ScrollPosition(idType: String.self)
            scrollPolicy.reset()
            if navigation.takePendingNaming(for: botID) {
                openDetails(focusingName: true)
            }
            await sessionStore.loadThread(id: botID)
            streams.subscribeEvents(for: botID, afterSeq: sessionStore.details[botID]?.resumeSeq)
            await bots.markSeen(botID)
            await loadUntilConversation()
            consumePendingVoice()
        }
        // Live events keep the bot's threads current while the chat is open;
        // after time away its page may hold none of them, so they load again.
        .task(id: scenePhase == .active ? botID : nil) {
            guard scenePhase == .active, bot?.isGroup != true else { return }
            await bots.loadSideChats(of: botID)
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
        if navigation.takePendingVoice(for: botID), bot?.isGroup != true {
            voiceMode = true
        }
    }

    private func transcript(_ bot: Bot) -> some View {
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
                        loadsHistoryOnScroll: !scrollPolicy.isFollowing,
                        onBrowseHistory: { scrollPolicy.stopFollowing() },
                        onHistoryWindowChange: { historyWindow = $0 }
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                    .frame(minHeight: historyWindow.hasEarlier ? viewport.size.height : nil, alignment: .bottom)
                }
            }

            TranscriptScrollToBottomButton(visible: !nearBottom) {
                scrollPolicy.scrollToBottom(
                    position: &scrollPosition,
                    reduceMotion: reduceMotion
                )
            }
        }
    }

    private var canWrite: Bool {
        connection?.canWriteWorkspace ?? true
    }

    private func composer(_ bot: Bot) -> some View {
        Group {
            if canWrite {
                let detail = sessionStore.details[bot.id]
                ChatComposer(
                    sessionID: bot.id,
                    fileRoot: nil,
                    running: ChatRunPolicy.current(sessionID: bot.id, session: detail?.session, detail: detail, streams: streams).showsCurrentWork,
                    stopping: streams.isCancelling(sessionID: bot.id),
                    messaging: ComposerMessaging(name: bot.name, bots: BotDirectory.mentionCandidates(for: bot, in: bots.bots)),
                    onSend: { text, _, attachments in
                        send(bot, text: text, attachments: attachments)
                    },
                    // A bot can be talked to on local servers; a group, which runs no
                    // turns of its own, or a Cloud bot cannot start local voice mode.
                    onVoice: (bot.isGroup || connection?.isCloud == true) ? nil : { voiceMode = true },
                    onCancel: {
                        Task { await streams.cancel(sessionID: bot.id) }
                    }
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

    private func send(_ bot: Bot, text: String, attachments: [AttachmentUpload]) {
        guard canWrite else { return }
        let browsing = !scrollPolicy.isFollowing
        scrollPolicy.resumeFollowing()
        if bot.isGroup {
            Task { await bots.postToGroup(bot.id, text: text, attachments: attachments) }
        } else {
            // A message to a running bot steers its turn.
            streams.sendMessage(sessionID: bot.id, text: text, planRequested: false, attachments: attachments)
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

nonisolated enum BotDetailsTransition {
    static func sourceID(for botID: String) -> String {
        "bot-details:\(botID)"
    }

    static func usesZoom(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }
}

private struct BotDetailsZoomTransitionModifier: ViewModifier {
    let sourceID: String
    let namespace: Namespace.ID
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if BotDetailsTransition.usesZoom(reduceMotion: reduceMotion) {
            content
                .navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            content
        }
    }
}

private extension View {
    func botDetailsTransition(
        sourceID: String,
        in namespace: Namespace.ID,
        reduceMotion: Bool
    ) -> some View {
        modifier(
            BotDetailsZoomTransitionModifier(
                sourceID: sourceID,
                namespace: namespace,
                reduceMotion: reduceMotion
            )
        )
    }
}
