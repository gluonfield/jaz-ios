import SwiftUI

private let botChatInitialEntries = 3
private let botChatEntryBatch = 8

struct BotChatWindow: Equatable {
    var firstID: String?
    var hasEarlier = false
}

/// The chat log: entries in time order, then what is on its way and who is
/// working.
struct BotChatLogView: View {
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenRoutines: () -> Void
    var onStarter: (String) -> Void
    var loadsHistoryOnScroll = false
    var onBrowseHistory: () -> Void = {}
    var onHistoryWindowChange: (BotChatWindow) -> Void = { _ in }

    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    /// Entries newer than the open chat arrive; the rest are simply there.
    @State private var openedAt = Date.now
    @State private var historyAnchor = BotChatHistoryAnchor()
    @State private var firstShownID: String?
    @State private var earlierVisible = false

    var body: some View {
        let detail = sessionStore.details[bot.id]
        // A group has no hello; a bot's opens its chat once the oldest page
        // is loaded. The desktop has a new bot type it first; here the
        // naming sheet covers the chat by then, so it is simply there.
        let hello = bot.isGroup || detail?.hasEarlier != false ? nil : BotChatBuilder.hello(bot: bot, at: bot.bornAt ?? openedAt)
        let log = BotChatBuilder.build(
            messages: detail?.messages ?? [],
            events: mergedEvents(detail?.events ?? []),
            hello: hello
        )

        let opening = opening(hasDetail: detail != nil, hello: hello, log: log)
        let start = firstShownID.flatMap { id in log.entries.firstIndex { $0.id == id } } ?? max(0, log.entries.count - botChatInitialEntries)
        let shown = log.entries.dropFirst(start)
        let hiddenCount = start
        let window = BotChatWindow(firstID: shown.first?.id, hasEarlier: hiddenCount > 0 || detail?.hasEarlier == true)

        // Render a small recent window on demand. Measured rows keep keyboard
        // and prepend anchoring stable; native lazy estimates did not.
        VStack(alignment: .leading, spacing: 0) {
            if let detail {
                if hiddenCount > 0 || detail.hasEarlier {
                    earlierButton(entries: log.entries, hiddenCount: hiddenCount)
                }
                if let error = sessionStore.historyErrors[bot.id] {
                    ErrorNotice(message: error)
                }
            } else if let error = sessionStore.detailErrors[bot.id] {
                ErrorNotice(message: "Couldn't load this chat", context: error)
            }
            ForEach(shown) { entry in
                BotChatEntryView(entry: entry, bot: bot, onOpenURL: onOpenURL, onOpenRoutines: onOpenRoutines)
                    .arriving(!entry.isFromUser && entry.date.map { $0 > openedAt } == true)
                    .id(entry.id)
                    .background(BotChatHistoryMarker(anchor: historyAnchor))
            }
            // A turn in progress redraws only the tail: its live state is
            // read there, not in the log.
            BotChatTail(bot: bot, doing: log.doing, waiting: log.waiting, opening: opening, onStarter: onStarter)
        }
        .onChange(of: window, initial: true) { _, window in
            firstShownID = window.firstID
            onHistoryWindowChange(window)
        }
        // Mentions and links in every bubble open here: a bot opens its chat.
        .environment(\.openURL, OpenURLAction { url in
            onOpenURL(url)
            return .handled
        })
    }

    /// How the chat opens, decided in one place: starters sit under the
    /// hello until the person speaks, and an empty group invites a first
    /// post.
    private func opening(hasDetail: Bool, hello: BotChatEntry?, log: BotChatLog) -> BotChatOpening {
        if bot.isGroup {
            return hasDetail && log.entries.isEmpty ? .groupInvite : .none
        }
        guard hello != nil, !log.entries.contains(where: \.isFromUser) else { return .none }
        return .starters
    }

    private func earlierButton(entries: [BotChatEntry], hiddenCount: Int) -> some View {
        Button {
            Task { await loadEarlier(entries: entries, hiddenCount: hiddenCount) }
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
        .disabled(sessionStore.loadingEarlierMessages.contains(bot.id))
        .padding(.bottom, 8)
        .onScrollVisibilityChange { earlierVisible = $0 }
        .onChange(of: earlierVisible && loadsHistoryOnScroll, initial: true) { _, _ in
            if earlierVisible && loadsHistoryOnScroll && sessionStore.historyErrors[bot.id] == nil {
                Task { await loadEarlier(entries: entries, hiddenCount: hiddenCount) }
            }
        }
    }

    private func loadEarlier(entries: [BotChatEntry], hiddenCount: Int) async {
        guard !sessionStore.loadingEarlierMessages.contains(bot.id) else { return }
        onBrowseHistory()
        var available = entries
        var before = hiddenCount
        if hiddenCount == 0 {
            await sessionStore.loadEarlierMessages(id: bot.id)
            guard let detail = sessionStore.details[bot.id], sessionStore.historyErrors[bot.id] == nil else { return }
            available = BotChatBuilder.build(messages: detail.messages, events: mergedEvents(detail.events)).entries
            before = available.firstIndex { $0.id == entries.first?.id } ?? 0
        }
        guard !available.isEmpty else { return }
        let restore = historyAnchor.capture()
        firstShownID = available[max(0, before - botChatEntryBatch)].id
        DispatchQueue.main.async { restore?() }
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
        // A failed send is not work, and a bot held on a question waits. A
        // bot at rest may still be working through its side chats.
        guard error == nil, !waiting else { return }
        if policy.showsCurrentWork {
            workers = [Worker(id: bot.id, avatar: bot.avatar, text: "\(bot.name) is \(doing ?? "working")…")]
            return
        }
        let sideChats = BotChatBuilder.runningSideChats(
            of: bot.id,
            children: detail?.acpChildren ?? [],
            events: (detail?.events ?? []) + streams.events(for: bot.id)
        )
        if !sideChats.isEmpty {
            workers = [Worker(id: bot.id, avatar: bot.avatar, text: "\(bot.name) is working on \(sideChats.joined(separator: ", "))…")]
        }
    }
}

/// How a chat that has not really started yet opens.
enum BotChatOpening {
    case none
    /// The hello is said and the person has not spoken.
    case starters
    /// A group with nothing in it.
    case groupInvite
}

/// The end of the chat: what is in flight and who is working, then how the
/// chat opens.
private struct BotChatTail: View {
    let bot: Bot
    var doing: String?
    var waiting: Bool
    var opening: BotChatOpening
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
        VStack(alignment: .leading, spacing: 0) {
            if !inFlight.isEmpty {
                inFlightRows(inFlight)
            }
            switch opening {
            case .groupInvite where inFlight.isEmpty:
                TranscriptStatusLabel(text: "Say something to the group")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            case .starters where inFlight.outgoing.isEmpty:
                BotStarters(onPick: onStarter)
            default:
                EmptyView()
            }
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
                    BotFace(avatar: worker.avatar, size: 20, mood: .working, live: true)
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

/// Things a new bot can start on, for someone who does not know yet what to
/// ask, as the desktop's `BotStarters`. Picking one sends it.
private struct BotStarters: View {
    var onPick: (String) -> Void

    private static let starters = [
        "Every morning, go through my inbox and tell me what needs me",
        "Before each meeting, brief me on who I am meeting",
        "Keep my CRM up to date from my email and chats",
        "Research a topic for me and send me a summary",
        "Remind me about follow-ups I owe people",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What should I take on first?")
                .font(JazFont.ui(15, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(Self.starters.enumerated()), id: \.offset) { index, starter in
                    Button {
                        onPick(starter)
                    } label: {
                        HStack(spacing: 12) {
                            Text(String(UnicodeScalar(UInt8(65 + index))))
                                .font(JazFont.ui(12, weight: .medium))
                                .foregroundStyle(JazTheme.ink2)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(JazTheme.border, lineWidth: 1)
                                )
                            Text(starter)
                                .font(JazFont.ui(15))
                                .foregroundStyle(JazTheme.ink)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(JazTheme.surface)
        )
        .padding(.trailing, userMessageLeadingGutter)
        .padding(.top, 8)
    }
}

/// How a message that arrives while the chat is open comes in: it rises a
/// little and fades in, as on the desktop.
private struct Arrival: ViewModifier {
    var arrives: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    func body(content: Content) -> some View {
        if arrives && !reduceMotion {
            content
                .opacity(settled ? 1 : 0)
                .offset(y: settled ? 0 : 8)
                .onAppear {
                    withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.35)) {
                        settled = true
                    }
                }
        } else {
            content
        }
    }
}

private extension View {
    func arriving(_ arrives: Bool) -> some View {
        modifier(Arrival(arrives: arrives))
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

enum BotChatTime {
    /// The time today, otherwise the date and time.
    static func string(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
