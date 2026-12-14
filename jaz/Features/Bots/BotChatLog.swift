import SwiftUI

private let botChatInitialEntries = 3
private let botChatEntryBatch = 8

struct BotChatWindow: Equatable {
    var firstID: String?
    /// Nothing shows yet because the chat's messages are still on their way.
    var isOpening = false
}

/// The chat log: entries in time order, messages on their way among them,
/// then who is working.
struct BotChatLogView: View {
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenFile: (FileReference) -> Void
    var onOpenRoutines: () -> Void
    var onStarter: (String) -> Void
    /// Sends what an artifact in the chat asks the bot.
    var onArtifactPrompt: (String) -> Void = { _ in }
    var loadsHistoryOnScroll = false
    var onBrowseHistory: () -> Void = {}
    var onHistoryWindowChange: (BotChatWindow) -> Void = { _ in }
    var onReplyJump: (String) -> Void = { _ in }

    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(BotStore.self) private var bots
    @Environment(AppLibraryStore.self) private var library: AppLibraryStore?
    @Environment(\.messageInteractions) private var messageActions

    @State private var helloDate = Date.now
    @State private var historyAnchor = BotChatHistoryAnchor()
    @State private var firstShownID: String?
    @State private var earlierVisible = false
    @State private var logCache = BotChatLogCache()

    var body: some View {
        let detail = sessionStore.details[bot.id]
        let detailRevision = sessionStore.detailRevisions[bot.id] ?? 0
        let liveEventRevision = streams.liveEventRevision(for: bot.id)
        let sends = streams.sends(for: bot.id)
        let identities = streams.sentIdentities(for: bot.id)
        let pending = bots.pendingPosts[bot.id] ?? []
        let apps = detail == nil ? [] : library?.apps(savedFrom: bot.id) ?? []
        let savedDrafts = library?.savedDrafts ?? [:]
        // A group has no hello; a bot's opens its chat once the oldest page
        // is loaded. The desktop has a new bot type it first; here the
        // naming sheet covers the chat by then, so it is simply there.
        let hello = bot.isGroup || detail?.hasEarlier != false ? nil : BotChatBuilder.hello(bot: bot, at: bot.bornAt ?? helloDate)
        let logSignature = BotChatLogCache.Signature(
            botID: bot.id,
            botName: bot.name,
            cursor: detail.map { $0.resumeSeq ?? 0 },
            detailRevision: detailRevision,
            liveEventRevision: liveEventRevision,
            sends: sends,
            identities: identities,
            pending: pending,
            apps: apps,
            savedDrafts: savedDrafts,
            hello: hello
        )
        let log = logCache.value(for: logSignature) {
            BotChatBuilder.build(
                messages: detail?.messages ?? [],
                events: mergedEvents(detail?.events ?? []),
                sends: sends,
                sentIdentities: identities,
                pending: pending,
                // The chat's own page sets where it opens; its apps join it there.
                apps: apps,
                savedDrafts: savedDrafts,
                hello: hello,
                botName: bot.name
            )
        }

        let opening = opening(hasDetail: detail != nil, hello: hello, log: log)
        let jump = messageActions?.state.jump
        let jumpIndex = jump.flatMap { target in log.entries.firstIndex { $0.address.matches(target.anchor) } }
        let currentStart = firstShownID.flatMap { id in log.entries.firstIndex { $0.id == id } }
            ?? max(0, log.entries.count - botChatInitialEntries)
        let start = min(currentStart, jumpIndex ?? currentStart)
        let shown = log.entries.dropFirst(start)
        let hiddenCount = start
        let window = BotChatWindow(
            firstID: shown.first?.id,
            isOpening: opening == .loading
        )

        // Render a small recent window on demand. Measured rows keep keyboard
        // and prepend anchoring stable; native lazy estimates did not.
        VStack(alignment: .leading, spacing: 0) {
            // While it loads, the chat's opening outline stands in for all of it.
            if opening != .loading {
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
                    BotChatEntryView(
                        entry: entry,
                        bot: bot,
                        onOpenURL: onOpenURL,
                        onOpenFile: onOpenFile,
                        onOpenRoutines: onOpenRoutines,
                        onArtifactPrompt: onArtifactPrompt
                    )
                        .modifier(Arrival(logCache.arrivals[entry.id] ?? .none))
                        .id(entry.id)
                        .background(BotChatHistoryMarker(anchor: historyAnchor))
                }
                BotChatTail(bot: bot, doing: log.doing, waiting: log.waiting, opening: opening, onStarter: onStarter)
            }
        }
        .onChange(of: window, initial: true) { _, window in
            firstShownID = window.firstID
            onHistoryWindowChange(window)
        }
        .task(id: jumpIndex.map { log.entries[$0].id + (jump?.id.uuidString ?? "") }) {
            guard let jumpIndex, let jump, let state = messageActions?.state else { return }
            let id = log.entries[jumpIndex].id
            firstShownID = shown.first?.id
            await Task.yield()
            guard !Task.isCancelled, state.jump == jump else { return }
            onReplyJump(id)
            state.finishJump(jump)
        }
        // Mentions and links in every bubble open here: a bot opens its chat.
        .environment(\.transcriptSessionID, bot.id)
        .environment(\.sentMessageChat, bot.isGroup ? .group(bot.id) : .thread(bot.id))
        .environment(\.openURL, OpenURLAction { url in
            onOpenURL(url)
            return .handled
        })
    }

    /// How the chat opens, decided in one place: nothing to show while a
    /// page is on its way is loading, starters sit under the hello until
    /// the person speaks, and an empty group invites a first post.
    private func opening(hasDetail: Bool, hello: BotChatEntry?, log: BotChatLog) -> BotChatOpening {
        if log.entries.isEmpty, pageOnItsWay(hasDetail: hasDetail) {
            return .loading
        }
        if bot.isGroup {
            return hasDetail && log.entries.isEmpty ? .groupInvite : .none
        }
        guard hello != nil, !log.entries.contains(where: \.isFromUser) else { return .none }
        return .starters
    }

    /// The first page is on its way until it or its failure arrives; after
    /// it, so is an earlier page being read.
    private func pageOnItsWay(hasDetail: Bool) -> Bool {
        hasDetail
            ? sessionStore.loadingEarlierMessages.contains(bot.id)
            : sessionStore.detailErrors[bot.id] == nil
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
        let live = streams.events(for: bot.id)
        guard !live.isEmpty else {
            return history
        }
        return SessionEventLogic.transcript(history + live)
    }
}

private final class BotChatLogCache {
    struct Signature: Equatable {
        var botID: String
        var botName: String
        var cursor: Int?
        var detailRevision: Int
        var liveEventRevision: Int
        var sends: [LiveTurn]
        var identities: [Int: UUID]
        var pending: [PendingGroupPost]
        var apps: [PublishedApp]
        var savedDrafts: [String: PublishedApp]
        var hello: BotChatEntry?
    }

    private var signature: Signature?
    private var log: BotChatLog?

    private var through: Int?
    private(set) var arrivals: [String: Arrival.Kind] = [:]

    func value(for next: Signature, build: () -> BotChatLog) -> BotChatLog {
        if let log, signature == next {
            return log
        }
        let built = build()
        let sameChat = signature?.botID == next.botID
        let existing = sameChat ? Set(log?.entries.map(\.id) ?? []) : []
        let previous = sameChat ? through : nil
        through = next.cursor.map { max(previous ?? 0, $0) }
        arrivals.removeAll(keepingCapacity: true)
        for entry in built.entries {
            switch entry.origin {
            case .local:
                if sameChat && !existing.contains(entry.id) {
                    arrivals[entry.id] = .sent
                }
            case let .event(seq):
                if let cursor = through {
                    through = max(cursor, seq)
                }
                if let previous, seq > previous, !entry.isFromUser, !existing.contains(entry.id) {
                    arrivals[entry.id] = .received
                }
            case nil:
                break
            }
        }
        signature = next
        log = built
        return built
    }
}

/// Who is working, and a reply that failed, below the log. Messages on their
/// way, and those never taken, are entries in the log itself.
private struct BotChatStatus {
    struct Worker: Identifiable {
        var id: String
        var avatar: BotAvatar
        var text: String
    }

    var workers: [Worker] = []
    var error: String?

    init(bot: Bot, doing: String?, waiting: Bool, bots: BotStore, sessions: SessionStore, streams: StreamCoordinator) {
        if bot.isGroup {
            workers = (bot.working ?? []).map { id in
                let member = bots.bot(id)
                return Worker(id: id, avatar: member?.avatar ?? .missing, text: "\(member?.name ?? "A bot") is working…")
            }
            return
        }
        let detail = sessions.details[bot.id]
        let live = streams.liveTurn(for: bot.id)
        error = live?.responseError
        let policy = ChatRunPolicy.current(sessionID: bot.id, session: detail?.session, detail: detail, streams: streams)
        // A failed send is not work, and a bot held on a question waits. A
        // bot at rest may still be working through its side chats.
        guard live?.error == nil, !waiting else { return }
        if policy.showsCurrentWork {
            workers = [Worker(id: bot.id, avatar: bot.avatar, text: "\(bot.name) is \(doing ?? "working")…")]
            return
        }
        let sideChats = BotChatBuilder.runningSideChats(
            of: bot.id,
            sideChats: bots.sideChats[bot.id] ?? [],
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
    /// Its messages are still on their way, and nothing else shows yet.
    case loading
    /// The hello is said and the person has not spoken.
    case starters
    /// A group with nothing in it.
    case groupInvite
}

/// The end of the chat: who is working and what failed, then how the chat
/// opens.
private struct BotChatTail: View {
    let bot: Bot
    var doing: String?
    var waiting: Bool
    var opening: BotChatOpening
    var onStarter: (String) -> Void

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = BotChatStatus(
            bot: bot,
            doing: doing,
            waiting: waiting,
            bots: bots,
            sessions: sessionStore,
            streams: streams
        )
        // Each row sits directly in this stack, so each makes its own entrance.
        VStack(alignment: .leading, spacing: 0) {
            if let error = status.error {
                ErrorNotice(message: error)
                    .padding(.top, 10)
            }
            ForEach(status.workers) { worker in
                HStack(spacing: 8) {
                    BotFace(avatar: worker.avatar, size: 22, mood: .working, live: true)
                    Text(worker.text)
                        .font(JazFont.ui(14))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .liveShimmer()
                }
                .accessibilityElement(children: .combine)
                .padding(.top, 16)
                .transition(.statusLine(reduceMotion: reduceMotion))
            }
            switch opening {
            case .groupInvite where status.workers.isEmpty:
                TranscriptStatusLabel(text: "Say something to the group")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            case .starters:
                BotStarters(onPick: onStarter)
            default:
                EmptyView()
            }
        }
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
            RoundedRectangle(cornerRadius: JazTheme.radiusBubble, style: .continuous)
                .fill(JazTheme.surface)
        )
        .padding(.trailing, userMessageLeadingGutter)
        .padding(.top, 8)
    }
}

/// A row owns its entrance until it lands, including when its saved copy
/// takes over. Loaded history starts in place.
private struct Arrival: ViewModifier {
    enum Kind {
        case none, sent, received
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entrance: Kind

    init(_ entrance: Kind) {
        _entrance = State(initialValue: entrance)
    }

    func body(content: Content) -> some View {
        content
            .opacity(entrance == .none ? 1 : 0)
            .offset(y: reduceMotion || entrance == .none ? 0 : entrance == .sent ? SentMessageMotion.rise : 8)
            .scaleEffect(!reduceMotion && entrance == .sent ? SentMessageMotion.initialScale : 1, anchor: .bottomTrailing)
            .onAppear {
                guard entrance != .none else {
                    return
                }
                let animation = reduceMotion ? Animation.easeOut(duration: 0.2)
                    : entrance == .sent ? SentMessageMotion.animation
                    : .timingCurve(0.2, 0, 0, 1, duration: 0.35)
                withAnimation(animation) {
                    entrance = .none
                }
            }
    }
}

private struct BotChatEntryView: View {
    let entry: BotChatEntry
    let bot: Bot
    var onOpenURL: (URL) -> Void
    var onOpenFile: (FileReference) -> Void
    var onOpenRoutines: () -> Void
    var onArtifactPrompt: (String) -> Void

    @Environment(BotStore.self) private var bots

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let time = entry.time {
                Text(BotChatTime.string(time))
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)
            }
            content
        }
        // Desktop's `mt-4` between runs and `mt-1` within one.
        .padding(.top, entry.startsRun ? 16 : 4)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.content {
        case let .user(text, attachments):
            UserMessageView(
                text: text,
                attachments: attachments,
                sessionID: bot.id,
                look: .sent,
                address: entry.address,
                sentTime: entry.date.map(BotChatTime.string),
                reply: entry.reply,
                delivery: entry.delivery,
                onOpenFileReference: onOpenFile,
                onOpenWebURL: onOpenURL
            )
            .equatable()
        case let .bot(botID, name, text):
            BotMessageBubble(
                speaker: botID.flatMap { bots.bot($0) },
                name: name,
                text: text,
                entry: entry,
                named: bot.isGroup,
                onOpenURL: onOpenURL,
                onOpenFile: onOpenFile
            )
        case let .activity(activity):
            BotActivityRow(activity: activity, onOpenRoutines: onOpenRoutines)
                .padding(.vertical, 4)
        case let .question(event, answer):
            if let permission = event.permission {
                PermissionCard(event: event, permission: permission, resolution: answer)
                    .padding(.vertical, 4)
            }
        case let .presented(presentation):
            if let surface = presentation.surface {
                PresentedSurfaceView(
                    surface: surface,
                    onOpenFileReference: onOpenFile,
                    onOpenWebURL: onOpenURL,
                    onArtifactPrompt: onArtifactPrompt
                )
                .padding(.vertical, 4)
            }
        case let .mcpApp(app):
            InlineMCPAppView(app: app, sendPrompt: onArtifactPrompt)
        case let .app(deliverable):
            AppDeliverableCard(deliverable: deliverable)
                .padding(.vertical, 4)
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
    var onOpenFile: (FileReference) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 16

    var body: some View {
        let trailingGutter = dynamicTypeSize.isAccessibilitySize ? JazSpacing.sm : 20
        HStack(alignment: .bottom, spacing: 10) {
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
            VStack(alignment: .leading, spacing: 4) {
                if named && entry.startsRun {
                    Text(name)
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle((speaker?.avatar.color ?? .gray).ink)
                        .padding(.horizontal, 4)
                }
                MessageRow(
                    edge: .leading,
                    widthLimit: { min($0 - trailingGutter, 720) },
                    fills: MarkdownText.fillsWidth(text)
                ) {
                    MarkdownText(
                        text: text,
                        fontSize: fontSize,
                        documentCards: true,
                        onOpenFileReference: onOpenFile,
                        onOpenWebURL: onOpenURL
                    )
                    .messageBubble(.received)
                    .environment(\.messageText, text)
                    .messageInteractions(
                        MessageInteractionTarget(
                            address: entry.address, role: .assistant, text: text, sentTime: entry.date.map(BotChatTime.string)
                        ),
                        quote: entry.reply
                    )
                }
            }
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

    /// The time today, otherwise the day alone.
    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
