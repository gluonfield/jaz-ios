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
                        detailsFocusesName = false
                        showingDetails = true
                    } label: {
                        HStack(spacing: 6) {
                            BotIcon(avatars: bots.avatars(for: bot), size: 22, working: bot.isWorking)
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
        .task(id: botID) {
            scrollPolicy.reset()
            if bots.takeFresh(botID) {
                detailsFocusesName = true
                showingDetails = true
            }
            await sessionStore.loadThread(id: botID)
            streams.subscribeEvents(for: botID, afterSeq: sessionStore.details[botID]?.latestEventSeq)
            await bots.markSeen(botID)
            await loadUntilConversation()
        }
        .task(id: "\(botID):\(bot?.isGroup == true)") {
            // A group runs no turns itself; who is working comes from the list.
            if bot?.isGroup == true {
                await bots.pollOpenChatUntilCancelled()
            }
        }
        .onChange(of: bot?.unread) { _, unread in
            guard unread == true else { return }
            Task { await bots.markSeen(botID) }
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
                onOpenURL: open,
                onOpenRoutines: {
                    detailsFocusesName = false
                    showingDetails = true
                },
                onStarter: { send(bot, text: $0, attachments: []) }
            )
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }

    private func composer(_ bot: Bot) -> some View {
        ChatComposer(
            sessionID: bot.id,
            fileRoot: nil,
            running: !bot.isGroup && botRunning(bot),
            stopping: streams.isCancelling(sessionID: bot.id),
            planAvailable: false,
            messaging: ComposerMessaging(name: bot.name, bots: mentionCandidates(for: bot)),
            onSend: { text, _, attachments in
                send(bot, text: text, attachments: attachments)
            },
            onCancel: {
                Task { await streams.cancel(sessionID: bot.id) }
            }
        )
        .id(bot.id)
        .padding(.bottom, 8)
    }

    private func botRunning(_ bot: Bot) -> Bool {
        if streams.isStreaming(sessionID: bot.id) { return true }
        let status = sessionStore.details[bot.id]?.session.status ?? bot.status
        return ["running", "starting"].contains(status)
    }

    /// A group mentions its members; a bot can mention any other bot.
    private func mentionCandidates(for bot: Bot) -> [Bot] {
        if bot.isGroup {
            let members = bot.members ?? []
            return members.compactMap { bots.bot($0) }
        }
        return bots.bots.filter { !$0.isGroup && $0.id != bot.id }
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

/// The chat log: entries in time order with time marks after a pause,
/// then sends in flight and who is working.
private struct BotChatLogView: View {
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenRoutines: () -> Void
    var onStarter: (String) -> Void

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    var body: some View {
        let detail = sessionStore.details[bot.id]
        let log = BotChatBuilder.build(
            messages: detail?.messages ?? [],
            events: mergedEvents(detail?.events ?? [])
        )
        let rows = BotChatRows.layout(log.entries, named: bot.isGroup)

        LazyVStack(alignment: .leading, spacing: 0) {
            if let detail, detail.hasEarlier {
                earlierButton
            }
            if detail == nil, let error = sessionStore.detailErrors[bot.id] {
                ErrorNotice(message: "Couldn't load this chat", context: error)
            } else if detail != nil, rows.isEmpty, !bot.isWorking, pendingIsEmpty {
                if bot.isGroup {
                    TranscriptStatusLabel(text: "Say something to the group")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    BotWelcome(onPick: onStarter)
                }
            }
            ForEach(rows) { row in
                BotChatRowView(
                    row: row,
                    bot: bot,
                    onOpenURL: onOpenURL,
                    onOpenRoutines: onOpenRoutines
                )
                .id(row.id)
            }
            BotChatTail(bot: bot, log: log)
        }
        // Mentions and links in every bubble open here: a bot opens its chat.
        .environment(\.openURL, OpenURLAction { url in
            onOpenURL(url)
            return .handled
        })
    }

    private var pendingIsEmpty: Bool {
        bot.isGroup
            ? (bots.pendingPosts[bot.id] ?? []).isEmpty
            : streams.liveTurn(for: bot.id) == nil
    }

    private var earlierButton: some View {
        Button {
            Task { await sessionStore.loadEarlierMessages(id: bot.id) }
        } label: {
            Group {
                if sessionStore.loadingEarlierMessages.contains(bot.id) {
                    ProgressView()
                } else {
                    Text("Load earlier messages")
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
    }

    /// History and live events as one list, without duplicates.
    private func mergedEvents(_ history: [SessionEvent]) -> [SessionEvent] {
        var events = history
        for event in streams.events(for: bot.id) {
            events = SessionEventLogic.merge(events, with: event)
        }
        return events
    }
}

/// A chat row with its place in a run of messages from one speaker.
struct BotChatRow: Identifiable, Hashable {
    var entry: BotChatEntry
    /// A time mark above the row, for the first row and after 30 minutes.
    var time: Date?
    var startsRun: Bool
    var endsRun: Bool
    var named: Bool

    var id: String {
        entry.id
    }
}

enum BotChatRows {
    static func layout(_ entries: [BotChatEntry], named: Bool) -> [BotChatRow] {
        var rows: [BotChatRow] = []
        var lastDate: Date?
        for (index, entry) in entries.enumerated() {
            var time: Date?
            if let date = entry.date {
                if lastDate.map({ date.timeIntervalSince($0) > 30 * 60 }) ?? true {
                    time = date
                }
                lastDate = date
            }
            let previous = index > 0 ? entries[index - 1] : nil
            let next = index + 1 < entries.count ? entries[index + 1] : nil
            rows.append(BotChatRow(
                entry: entry,
                time: time,
                startsRun: time != nil || !sameSpeaker(previous, entry),
                endsRun: !sameSpeaker(entry, next) || next.map { pause(between: entry, and: $0) } == true,
                named: named
            ))
        }
        return rows
    }

    private static func pause(between entry: BotChatEntry, and next: BotChatEntry) -> Bool {
        guard let date = entry.date, let nextDate = next.date else { return false }
        return nextDate.timeIntervalSince(date) > 30 * 60
    }

    private static func sameSpeaker(_ lhs: BotChatEntry?, _ rhs: BotChatEntry?) -> Bool {
        switch (lhs?.content, rhs?.content) {
        case (.user, .user):
            return true
        case let (.bot(left, _, _), .bot(right, _, _)):
            return left == right
        default:
            return false
        }
    }
}

private struct BotChatRowView: View {
    let row: BotChatRow
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenRoutines: () -> Void

    @Environment(BotStore.self) private var bots

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let time = row.time {
                Text(BotChatTime.string(time))
                    .font(JazFont.ui(11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
            }
            content
        }
        .padding(.top, row.startsRun && row.time == nil ? 10 : 2)
    }

    @ViewBuilder
    private var content: some View {
        switch row.entry.content {
        case let .user(text, attachments):
            UserMessageView(
                text: text,
                attachments: attachments,
                sessionID: bot.id,
                onOpenWebURL: onOpenURL
            )
        case let .bot(botID, name, text):
            BotMessageBubble(
                speaker: botID.flatMap { bots.bot($0) },
                name: name,
                text: text,
                showsName: row.named && row.startsRun,
                showsFace: row.named && row.endsRun,
                named: row.named,
                onOpenURL: onOpenURL
            )
        case let .activity(activity):
            BotActivityRow(activity: activity, onOpenRoutines: onOpenRoutines)
                .padding(.vertical, 4)
        case let .question(event, answer):
            if let permission = event.permission {
                PermissionCard(event: event, permission: permission, resolution: answer)
                    .padding(.vertical, 4)
            }
        }
    }
}

private struct BotMessageBubble: View {
    var speaker: Bot?
    var name: String
    var text: String
    var showsName: Bool
    var showsFace: Bool
    var named: Bool
    var onOpenURL: (URL) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if named {
                Group {
                    if showsFace {
                        BotFace(avatar: speaker?.avatar ?? .missing, size: 28)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                if showsName {
                    Text(name)
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle((speaker?.avatar.color ?? .gray).ink)
                        .padding(.leading, 4)
                }
                bubble
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                            .fill(JazTheme.surface)
                    )
                    .messageContextMenu(text: text)
            }
            Spacer(minLength: userMessageLeadingGutter)
        }
    }

    @ViewBuilder
    private var bubble: some View {
        if BotDirectory.isInlineMessage(text) {
            MentionText(text: text, fontSize: 16)
        } else {
            BoundedMarkdownText(text: text, onOpenWebURL: onOpenURL)
        }
    }
}

private struct BotActivityRow: View {
    var activity: BotChatActivity
    var onOpenRoutines: () -> Void

    var body: some View {
        let line = HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.jazSystem(11, weight: .medium))
            Text(text)
                .font(JazFont.ui(12))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(JazTheme.ink3)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 24)

        if case .createdRoutine = activity {
            Button(action: onOpenRoutines) {
                line
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the bot's routines")
        } else {
            line
        }
    }

    private var symbol: String {
        switch activity {
        case .messaged: "arrow.up.right"
        case .messageFrom: "arrow.down.left"
        case .inGroup: "person.2"
        case .unreachable: "exclamationmark.circle"
        case .switchedAgent: "arrow.left.arrow.right"
        case .createdRoutine: "calendar.badge.plus"
        }
    }

    private var text: String {
        switch activity {
        case let .messaged(label): "Messaged \(label)"
        case let .messageFrom(label): "Message from \(label)"
        case let .inGroup(label): "In \(label)"
        case let .unreachable(label): "Couldn't reach \(label)"
        case let .switchedAgent(agent): "Switched to \(AgentCatalog.visual(for: agent).displayName)"
        case let .createdRoutine(name): "Created routine · \(name)"
        }
    }
}

/// What is on its way and who is working, below the log.
private struct BotChatTail: View {
    let bot: Bot
    let log: BotChatLog

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if bot.isGroup {
                ForEach(bots.pendingPosts[bot.id] ?? []) { post in
                    UserMessageView(
                        text: post.text,
                        attachments: post.attachments.map {
                            MessageAttachmentItem(live: LiveAttachment(id: $0.id, name: $0.name, mimeType: $0.mimeType, size: $0.size, uploading: true))
                        },
                        sessionID: nil
                    )
                    .opacity(0.7)
                }
                ForEach(bot.working ?? [], id: \.self) { memberID in
                    let member = bots.bot(memberID)
                    BotWorkingRow(
                        avatar: member?.avatar ?? .missing,
                        text: "\(member?.name ?? "A bot") is working…"
                    )
                }
            } else {
                if let live = streams.liveTurn(for: bot.id), showsOptimisticUser(live) {
                    UserMessageView(
                        text: live.user,
                        attachments: live.attachments.map(MessageAttachmentItem.init(live:)),
                        sessionID: bot.id
                    )
                }
                if let error = streams.liveTurn(for: bot.id)?.error {
                    ErrorNotice(message: error)
                }
                if working, !log.waiting {
                    BotWorkingRow(avatar: bot.avatar, text: "\(bot.name) is \(log.doing ?? "working")…")
                }
            }
        }
        .padding(.top, 10)
    }

    private var working: Bool {
        if streams.isStreaming(sessionID: bot.id) { return true }
        let status = sessionStore.details[bot.id]?.session.status ?? bot.status
        return ["running", "starting"].contains(status)
    }

    private func showsOptimisticUser(_ live: LiveTurn) -> Bool {
        let messages = sessionStore.details[bot.id]?.messages ?? []
        return LiveTurnReconciler.matchingUserIndex(in: messages, liveTurn: live) == nil
    }
}

private struct BotWorkingRow: View {
    var avatar: BotAvatar
    var text: String

    var body: some View {
        HStack(spacing: 8) {
            BotFace(avatar: avatar, size: 20, working: true)
            Text(text)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
                .liveShimmer()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Things a new bot can start on, for someone who does not know yet what to
/// ask. They show only until the user says anything; picking one sends it.
private struct BotWelcome: View {
    var onPick: (String) -> Void

    private static let starters = [
        "Every morning, go through my inbox and tell me what needs me",
        "Before each meeting, brief me on who I am meeting",
        "Keep my CRM up to date from my email and chats",
        "Research a topic for me and send me a summary",
        "Remind me about follow-ups I owe people",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hi! What should I take care of? Pick one, or tell me in your own words.")
                .font(JazFont.ui(16))
                .foregroundStyle(JazTheme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(JazTheme.surface)
                )
                .padding(.trailing, userMessageLeadingGutter)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.starters, id: \.self) { starter in
                    Button {
                        onPick(starter)
                    } label: {
                        Text(starter)
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                    .fill(JazTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                    .strokeBorder(JazTheme.border, lineWidth: 0.5)
            )
        }
        .padding(.top, 8)
    }
}

enum BotChatTime {
    /// The time today, otherwise the date and time.
    static func string(_ date: Date, now: Date = .now) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
