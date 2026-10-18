import SwiftUI

/// How many of the latest entries a chat opens with, and how many more each
/// request for earlier messages shows.
private let botChatEntryBatch = 30

/// The chat log: entries in time order, then what is on its way and who is
/// working.
struct BotChatLogView: View {
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenRoutines: () -> Void
    var onStarter: (String) -> Void

    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    @State private var shownCount = botChatEntryBatch

    var body: some View {
        let detail = sessionStore.details[bot.id]
        let log = BotChatBuilder.build(
            messages: detail?.messages ?? [],
            events: mergedEvents(detail?.events ?? [])
        )

        let shown = log.entries.suffix(shownCount)
        let hiddenCount = log.entries.count - shown.count

        // Measured rather than lazy, as in a thread: keeping the text above
        // the composer in place as the keyboard moves needs the real content
        // height. A lazy stack's estimate swings by thousands of points, and
        // its layout can then spin without settling. Showing the latest
        // entries keeps the measuring short.
        VStack(alignment: .leading, spacing: 0) {
            if let detail {
                if hiddenCount > 0 || detail.hasEarlier {
                    earlierButton(fetches: hiddenCount == 0)
                }
            } else if let error = sessionStore.detailErrors[bot.id] {
                ErrorNotice(message: "Couldn't load this chat", context: error)
            }
            ForEach(shown) { entry in
                BotChatEntryView(entry: entry, bot: bot, onOpenURL: onOpenURL, onOpenRoutines: onOpenRoutines)
                    .id(entry.id)
            }
            // A turn in progress redraws only the tail: its live state is
            // read there, not in the log.
            BotChatTail(
                bot: bot,
                doing: log.doing,
                waiting: log.waiting,
                startsChat: detail != nil && log.entries.isEmpty,
                onStarter: onStarter
            )
        }
        // Mentions and links in every bubble open here: a bot opens its chat.
        .environment(\.openURL, OpenURLAction { url in
            onOpenURL(url)
            return .handled
        })
        // New messages extend what is shown, so nothing above the reader moves.
        .onChange(of: log.entries.last?.id) { previous, _ in
            guard let previous, let index = log.entries.lastIndex(where: { $0.id == previous }) else { return }
            shownCount += log.entries.count - 1 - index
        }
    }

    /// Shows the earlier entries already loaded, then fetches older pages.
    private func earlierButton(fetches: Bool) -> some View {
        Button {
            shownCount += botChatEntryBatch
            if fetches {
                Task { await sessionStore.loadEarlierMessages(id: bot.id) }
            }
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

/// Messages on their way and who is working, below the log: a bot's own
/// send is a live turn, a group's posts wait in the store.
struct BotChatInFlight {
    struct Outgoing: Identifiable {
        var id: String
        var text: String
        var attachments: [MessageAttachmentItem]
        /// The thread holding uploaded images; nil while they still upload.
        var sessionID: String?
    }

    struct Worker: Identifiable {
        var id: String
        var avatar: BotAvatar
        var text: String
    }

    var outgoing: [Outgoing] = []
    var workers: [Worker] = []
    var error: String?

    var isEmpty: Bool {
        outgoing.isEmpty && workers.isEmpty && error == nil
    }

    init(bot: Bot, doing: String?, waiting: Bool, bots: BotStore, sessions: SessionStore, streams: StreamCoordinator) {
        if bot.isGroup {
            outgoing = (bots.pendingPosts[bot.id] ?? []).map { post in
                Outgoing(
                    id: post.id.uuidString,
                    text: post.text,
                    attachments: post.attachments.map {
                        MessageAttachmentItem(live: LiveAttachment(id: $0.id, name: $0.name, mimeType: $0.mimeType, size: $0.size, uploading: true))
                    }
                )
            }
            workers = (bot.working ?? []).map { id in
                let member = bots.bot(id)
                return Worker(id: id, avatar: member?.avatar ?? .missing, text: "\(member?.name ?? "A bot") is working…")
            }
            return
        }
        let detail = sessions.details[bot.id]
        let live = streams.liveTurn(for: bot.id)
        if let live, LiveTurnReconciler.matchingUserIndex(in: detail?.messages ?? [], liveTurn: live) == nil {
            outgoing = [Outgoing(
                id: "live",
                text: live.user,
                attachments: live.attachments.map(MessageAttachmentItem.init(live:)),
                sessionID: bot.id
            )]
        }
        error = live?.error
        let policy = ChatRunPolicy.current(sessionID: bot.id, session: detail?.session, detail: detail, streams: streams)
        // A failed send is not work, and a bot held on a question waits.
        if error == nil, policy.showsCurrentWork, !waiting {
            workers = [Worker(id: bot.id, avatar: bot.avatar, text: "\(bot.name) is \(doing ?? "working")…")]
        }
    }
}

/// The end of the chat: a new chat's opening, or what is in flight.
private struct BotChatTail: View {
    let bot: Bot
    var doing: String?
    var waiting: Bool
    var startsChat: Bool
    var onStarter: (String) -> Void

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    var body: some View {
        let inFlight = BotChatInFlight(
            bot: bot,
            doing: doing,
            waiting: waiting,
            bots: bots,
            sessions: sessionStore,
            streams: streams
        )
        if startsChat, inFlight.isEmpty {
            if bot.isGroup {
                TranscriptStatusLabel(text: "Say something to the group")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                BotWelcome(onPick: onStarter)
            }
        } else {
            inFlightRows(inFlight)
        }
    }

    private func inFlightRows(_ inFlight: BotChatInFlight) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(inFlight.outgoing) { message in
                UserMessageView(text: message.text, attachments: message.attachments, sessionID: message.sessionID)
            }
            if let error = inFlight.error {
                ErrorNotice(message: error)
            }
            ForEach(inFlight.workers) { worker in
                HStack(spacing: 8) {
                    BotFace(avatar: worker.avatar, size: 20, working: true)
                    Text(worker.text)
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .liveShimmer()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 10)
    }
}

private struct BotChatEntryView: View {
    let entry: BotChatEntry
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenRoutines: () -> Void

    @Environment(BotStore.self) private var bots

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let time = entry.time {
                Text(BotChatTime.string(time))
                    .font(JazFont.ui(11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
            }
            content
        }
        .padding(.top, entry.startsRun && entry.time == nil ? 10 : 2)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.content {
        case let .user(text, attachments):
            UserMessageView(text: text, attachments: attachments, sessionID: bot.id, onOpenWebURL: onOpenURL)
        case let .bot(botID, name, text):
            BotMessageBubble(
                speaker: botID.flatMap { bots.bot($0) },
                name: name,
                text: text,
                entry: entry,
                named: bot.isGroup,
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

/// A bot's message on the left; in a group its name opens a run and its
/// face closes it.
private struct BotMessageBubble: View {
    var speaker: Bot?
    var name: String
    var text: String
    var entry: BotChatEntry
    var named: Bool
    var onOpenURL: (URL) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if named {
                Group {
                    if entry.endsRun {
                        BotFace(avatar: speaker?.avatar ?? .missing, size: 28)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                if named && entry.startsRun {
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
                    .environment(\.messageText, text)
            }
            Spacer(minLength: userMessageLeadingGutter)
        }
    }

    /// A short message hugs its text; block markdown takes the full renderer.
    @ViewBuilder
    private var bubble: some View {
        if BotChatBuilder.isInlineMessage(text) {
            SelectableText(text: MentionText.attributed(text, fontSize: 16))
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
        case .unreachable: "exclamationmark.circle"
        case .switchedAgent: "arrow.left.arrow.right"
        case .createdRoutine: "calendar.badge.plus"
        }
    }

    private var text: String {
        switch activity {
        case let .messaged(label): "Messaged \(label)"
        case let .messageFrom(label): "Message from \(label)"
        case let .unreachable(label): "Couldn't reach \(label)"
        case let .switchedAgent(agent): "Switched to \(AgentCatalog.visual(for: agent).displayName)"
        case let .createdRoutine(name): "Created routine · \(name)"
        }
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
    static func string(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
