import Foundation

// MARK: - Events a bot's thread carries

struct RoomMessageEvent: Codable, Hashable, Sendable {
    var speaker: String
    var botID: String?
    var name: String
    var text: String
    var attachments: [Attachment]?

    enum CodingKeys: String, CodingKey {
        case speaker
        case botID = "bot_id"
        case name
        case text
        case attachments
    }

    var isFromUser: Bool {
        speaker == "user"
    }
}

/// What a bot did, in the words its chat events and its activity share.
nonisolated enum BotActivityKind: String, Codable, Sendable {
    /// A side chat the bot started.
    case sideChat = "side_chat"
    case routine
    case task
    case commitment
    case messageSent = "message_sent"
    case messageReceived = "message_received"
    case unreachable
    /// The bot changed its AGENTS.md or MEMORY.md.
    case fileChanged = "file_changed"
    /// The person edited one of the bot's files.
    case fileEdited = "file_edited"
    /// A kind this app does not show.
    case other

    /// Messaging another bot or a change to the bot's files starts no work.
    var opensTurn: Bool {
        switch self {
        case .messageSent, .fileChanged, .fileEdited: false
        default: true
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BotActivityKind(rawValue: raw) ?? .other
    }
}

struct BotActivityEvent: Codable, Hashable, Sendable {
    var kind: BotActivityKind
    var label: String
}

struct LoopCreatedEvent: Codable, Hashable, Sendable {
    var loopName: String

    enum CodingKeys: String, CodingKey {
        case loopName = "loop_name"
    }
}

// MARK: - The chat they read as

nonisolated enum BotChatActivity: Hashable, Sendable {
    case messaged(String)
    case messageFrom(String)
    case unreachable(String)
    case switchedAgent(String)
    case createdRoutine(String)
}

struct BotChatEntry: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case user(text: String, attachments: [MessageAttachmentItem])
        case bot(botID: String?, name: String, text: String)
        case activity(BotChatActivity)
        case question(event: SessionEvent, answer: ACPPermission?)
        /// An artifact, a map or a view Jaz showed in the chat.
        case presented(PresentationEvent)
        /// An app the bot published, or holds for the person's approval.
        case app(AppDeliverable)
        case mcpApp(MCPAppEvent)
    }

    var id: String
    var date: Date?
    var content: Content
    var address = MessageAddress()
    var reply: MessageReply?
    /// A time mark above the entry: on the first one and after a pause.
    var time: Date?
    /// Consecutive messages from one speaker form a run; a time mark ends it.
    var startsRun = true
    var endsRun = true
    /// The local send time drives the entrance, independently of the saved
    /// message's date and the position of a post whose files still upload.
    var localSentAt: Date?
    /// Where the person's message stands on its way to the server; nil once
    /// the thread has it.
    var delivery: SentMessageDelivery?

    /// A message the person sent, shown as the chat will show it once its
    /// thread has it.
    static func sent(
        id: String,
        at date: Date,
        text: String,
        attachments: [MessageAttachmentItem],
        delivery: SentMessageDelivery?,
        reply: MessageReply? = nil
    ) -> BotChatEntry {
        BotChatEntry(id: id, date: date, content: .user(text: text, attachments: attachments), reply: reply, localSentAt: date, delivery: delivery)
    }

    var isFromUser: Bool {
        if case .user = content {
            return true
        }
        return false
    }
}

/// A group post on its way. It is in the chat from the moment it is sent,
/// and its copy from the room takes over its entry, so the post neither
/// jumps nor shows twice. One the room never took stays, not sent.
struct PendingGroupPost: Hashable {
    var id = UUID()
    var text: String
    var attachments: [AttachmentUpload]
    var sentAt: Date
    var delivery = LiveTurn.Delivery.sending
    /// The files as uploaded; nil until then. The post shows them, and the
    /// room's copy carries the same ids, which tells one photo from another.
    var uploaded: [Attachment]?
    /// The latest event the chat had loaded when it was posted; its copy
    /// comes after it.
    var afterSeq: Int

    var entryID: String {
        "pending:\(id.uuidString)"
    }
}

private extension LiveTurn {
    var entryID: String {
        BotChatBuilder.sentEntryID(sendID)
    }
}

struct BotChatLog: Hashable, Sendable {
    var entries: [BotChatEntry] = []
    /// What the latest turn has the bot doing, when an activity started it.
    var doing: String?
    /// A bot held on the user's answer to its question is waiting, not working.
    var waiting = false
}

// A bot's chat, projected from its thread like the desktop `botChat`:
// typed and spoken turns, messages sent with send_message, what Jaz showed
// there, answered questions, and activity rows. Narration, reasoning and tool
// calls stay private, except the apps the bot published.
enum BotChatBuilder {
    /// A time mark returns after half an hour without messages.
    static let pause: TimeInterval = 30 * 60

    /// A bot's turn opens when the person speaks to it or an activity, such as
    /// a routine or another bot's message, starts work.
    static func opensTurn(_ event: SessionEvent) -> Bool {
        if event.roomMessage?.isFromUser == true { return true }
        return event.botActivity?.kind.opensTurn ?? false
    }

    /// A bot's hello: the first message in its chat, as old as the bot.
    static func hello(bot: Bot, at date: Date) -> BotChatEntry {
        BotChatEntry(
            id: "hello",
            date: date,
            content: .bot(botID: bot.id, name: bot.name, text: "Hi, I'm \(bot.name). Tell me what you need, or pick something to start with.")
        )
    }

    /// The titles of a bot's side chats that are still running. Each thread
    /// counts as its newest report says, from the bot's list of its threads,
    /// the child snapshots or the chat's events; ties go to the later source.
    /// A report without a title keeps the one an earlier report gave.
    static func runningSideChats(of botID: String, sideChats: [JazSession], children: [ACPJobSnapshot], events: [SessionEvent]) -> [String] {
        var latest: [String: (title: String, state: String, at: Date)] = [:]
        func see(_ id: String, title: String?, slug: String, state: String, at: String) {
            let at = ISODate.parse(at) ?? .distantPast
            let seen = latest[id]
            if let seen, seen.at > at {
                return
            }
            latest[id] = (title ?? seen?.title ?? slug, state, at)
        }
        for thread in sideChats {
            see(thread.id, title: thread.title, slug: thread.slug, state: thread.status, at: thread.updatedAt)
        }
        for child in children {
            see(child.id, title: child.title, slug: child.slug, state: child.state, at: child.updatedAt)
        }
        for event in events where event.type == "acp" {
            guard let acp = event.acp, acp.parentID == botID, acp.id != botID else { continue }
            see(acp.id, title: acp.title, slug: acp.slug, state: acp.state, at: event.at)
        }
        return latest.values
            .filter { SessionEventLogic.isACPStateRunning($0.state) }
            .map(\.title)
            .sorted()
    }

    /// The entry of a message sent from this device, before and after its
    /// stored copy arrives.
    static func sentEntryID(_ sendID: UUID) -> String {
        "live:\(sendID.uuidString)"
    }

    /// `sends` are the messages sent to the bot that its thread has not
    /// stored yet and `pending` are posts on their way to a group. Each is
    /// an entry like any other until its copy reaches the thread, and the
    /// copy then takes over that entry, so the message neither moves nor
    /// shows twice. `sentIdentities` names the send each stored message
    /// came from, so the entry stays the same row after the send is over.
    /// `apps` are the apps saved from this chat, as the server lists them:
    /// a local server keeps a bot's tool calls out of its chat's history, so
    /// they are what shows a published app once its call has scrolled away.
    /// `savedDrafts` names the app each approved draft became, by its id.
    static func build(
        messages: [ChatMessage],
        events: [SessionEvent],
        sends: [LiveTurn] = [],
        sentIdentities: [Int: UUID] = [:],
        pending: [PendingGroupPost] = [],
        apps: [PublishedApp] = [],
        savedDrafts: [String: PublishedApp] = [:],
        hello: BotChatEntry? = nil,
        botName: String = ""
    ) -> BotChatLog {
        enum Item {
            case message(ChatMessage)
            case event(SessionEvent)
            case entry(BotChatEntry)
        }
        let takenOver = copies(of: sends, pending: pending, messages: messages, sentIdentities: sentIdentities, events: events)
        var items: [(date: Date?, index: Int, item: Item)] = []
        var spokenCalls: Set<String> = []
        for message in messages where message.role == "user" {
            items.append((ISODate.parse(message.createdAt), items.count, .message(message)))
        }
        var voiceIndexes: [String: Int] = [:]
        for event in SessionEventLogic.placingMCPApps(events, messages: messages) {
            guard let voice = event.voice else {
                items.append((ISODate.parse(event.at), items.count, .event(event)))
                continue
            }
            if voice.isFromUser {
                spokenCalls.insert(voice.callID)
            }
            let date = ISODate.parse(voice.at) ?? ISODate.parse(event.at)
            let content: BotChatEntry.Content = voice.isFromUser
                ? .user(text: voice.text, attachments: [])
                : .bot(botID: event.sessionID, name: botName, text: voice.text)
            let entry = BotChatEntry(id: voice.transcriptID, date: date, content: content)
            if let existingIndex = voiceIndexes[voice.transcriptID] {
                items[existingIndex] = (items[existingIndex].date ?? date, items[existingIndex].index, .entry(entry))
            } else {
                voiceIndexes[voice.transcriptID] = items.count
                items.append((date, items.count, .entry(entry)))
            }
        }
        let latest = items.compactMap(\.date).max()
        let sent = sentEntries(sends: sends, pending: pending, after: latest)
        let sentByID = Dictionary(uniqueKeysWithValues: sent.map { ($0.id, $0) })
        for entry in sent where !takenOver.values.contains(entry.id) {
            items.append((entry.date, items.count, .entry(entry)))
        }
        // An app whose call the chat still holds shows where it was published;
        // the server's list adds the ones whose calls it no longer does.
        let published = publishedApps(in: events)
        let listed = apps
            .filter { app in !published.contains { $0.app.approved(savedDrafts).savedAppID == app.id } }
            .map { (id: $0.id, at: $0.createdAt ?? $0.updatedAt ?? "", app: AppDeliverable(app: $0)) }
        for (id, at, app) in published + listed {
            let date = ISODate.parse(at)
            items.append((date, items.count, .entry(BotChatEntry(id: "app:\(id)", date: date, content: .app(app)))))
        }
        items.sort { lhs, rhs in
            let left = lhs.date ?? .distantPast
            let right = rhs.date ?? .distantPast
            if left != right { return left < right }
            return lhs.index < rhs.index
        }

        var entries: [BotChatEntry] = hello.map { [$0] } ?? []
        var questionIndexes: [String: Int] = [:]
        var answers: [String: ACPPermission] = [:]
        var turnActivity: BotActivityEvent?

        for (date, _, item) in items {
            switch item {
            case let .message(message):
                turnActivity = nil
                // A delegated request is visible as a fallback until the call's speech arrives.
                if message.blocks.contains(where: { $0.type == "voice_context" && $0.id.map(spokenCalls.contains) == true }) {
                    continue
                }
                let id = entryID(message)
                let sent = takenOver[id].flatMap { sentByID[$0] }
                entries.append(BotChatEntry(
                    id: sent?.id ?? sentIdentities[message.seq].map { sentEntryID($0) } ?? id,
                    date: date,
                    content: .user(
                        text: userText(message),
                        attachments: message.blocks
                            .filter { $0.type == "attachment" }
                            .map(MessageAttachmentItem.init(block:))
                    ),
                    address: message.messageAddress,
                    reply: message.reply ?? sent?.reply,
                    localSentAt: sent?.localSentAt
                ))
            case let .event(event):
                let key = entryID(event)
                if opensTurn(event) {
                    turnActivity = event.botActivity
                }
                if let room = event.roomMessage {
                    let content: BotChatEntry.Content = room.isFromUser
                        ? .user(text: room.text, attachments: (room.attachments ?? []).map(MessageAttachmentItem.init(attachment:)))
                        : .bot(botID: room.botID, name: room.name, text: room.text)
                    let sent = takenOver[key].flatMap { sentByID[$0] }
                    entries.append(BotChatEntry(
                        id: sent?.id ?? key, date: date, content: content, address: event.messageAddress,
                        localSentAt: sent?.localSentAt
                    ))
                } else if let activity = event.botActivity {
                    let shown: BotChatActivity? = switch activity.kind {
                    case .messageSent: .messaged(activity.label)
                    case .messageReceived: .messageFrom(activity.label)
                    case .unreachable: .unreachable(activity.label)
                    case .routine, .task, .commitment, .sideChat, .fileChanged, .fileEdited, .other: nil
                    }
                    if let shown {
                        entries.append(BotChatEntry(id: key, date: date, content: .activity(shown)))
                    }
                } else if let app = event.presentedMCPApp {
                    entries.append(BotChatEntry(id: key, date: date, content: .mcpApp(app)))
                } else if event.type == "artifact" {
                    if let presentation = event.presentation, presentation.presented == true, presentation.surface != nil {
                        entries.append(BotChatEntry(id: key, date: date, content: .presented(presentation)))
                    }
                } else if event.type == "permission_request",
                          let permission = event.permission,
                          SessionEventLogic.hasPermissionSurface(permission) {
                    // A question asked again replaces its card; the latest one is answered.
                    if let index = questionIndexes[permission.id] {
                        entries[index].content = .question(event: event, answer: nil)
                    } else {
                        questionIndexes[permission.id] = entries.count
                        entries.append(BotChatEntry(
                            id: "question:\(permission.id)",
                            date: date,
                            content: .question(event: event, answer: nil)
                        ))
                    }
                } else if event.type == "permission_response", let permission = event.permission {
                    answers[permission.id] = permission
                } else if let created = event.loopCreated {
                    entries.append(BotChatEntry(id: key, date: date, content: .activity(.createdRoutine(created.loopName))))
                } else if event.type == "agent_switch" {
                    entries.append(BotChatEntry(id: key, date: date, content: .activity(.switchedAgent(event.content ?? ""))))
                }
            case let .entry(entry):
                entries.append(entry)
            }
        }

        var waiting = false
        for (id, index) in questionIndexes {
            guard case let .question(event, _) = entries[index].content else { continue }
            entries[index].content = .question(event: event, answer: answers[id])
            if !answers.keys.contains(id) {
                waiting = true
            }
        }
        markRuns(&entries)

        let doing: String? = switch turnActivity?.kind {
        case .messageReceived: "working on \(turnActivity?.label ?? "")'s message"
        case .routine: "running \(turnActivity?.label ?? "")"
        default: nil
        }
        return BotChatLog(entries: entries, doing: doing, waiting: waiting)
    }

    /// The apps the bot's own run published, by the call that made each. A
    /// call is dated when it was first reported and read as it was last
    /// reported, so its card stays where it stands while the app is saved
    /// and leaves if the save failed. A side chat's apps belong to its own
    /// thread.
    private static func publishedApps(in events: [SessionEvent]) -> [(id: String, at: String, app: AppDeliverable)] {
        var calls: [(id: String, at: String, app: AppDeliverable?)] = []
        var indexes: [String: Int] = [:]
        for event in events where event.type == "acp_tool" || event.type == "acp" {
            guard let acp = event.acp, acp.id == event.sessionID else { continue }
            for call in acp.toolCalls ?? [] where AppTool.isAppToolCall(call) {
                let app = AppTool.deliverable(for: call)
                if let index = indexes[call.id] {
                    calls[index].app = app
                } else {
                    indexes[call.id] = calls.count
                    calls.append((call.id, event.at, app))
                }
            }
        }
        return calls.compactMap { call in call.app.map { (call.id, call.at, $0) } }
    }

    /// The messages on their way, as entries. A send is dated when it was
    /// sent; a post sorts after all the chat has (`latest`), as the room dates
    /// its copy when the post arrives there, after its files.
    private static func sentEntries(sends: [LiveTurn], pending: [PendingGroupPost], after latest: Date?) -> [BotChatEntry] {
        var entries: [BotChatEntry] = []
        for send in sends {
            let attachments = send.attachments.map(MessageAttachmentItem.init(live:))
            entries.append(.sent(
                id: send.entryID,
                at: send.at,
                text: send.user,
                attachments: attachments,
                delivery: SentMessageDelivery(id: send.sendID, send.delivery),
                reply: send.reply
            ))
        }
        for post in pending {
            let attachments = post.uploaded?.map(MessageAttachmentItem.init(attachment:)) ?? post.attachments.map { upload in
                MessageAttachmentItem(live: LiveAttachment(
                    id: upload.id,
                    name: upload.name,
                    mimeType: upload.mimeType,
                    size: upload.size,
                    uploading: post.delivery == .sending
                ))
            }
            var entry = BotChatEntry.sent(
                id: post.entryID,
                at: post.sentAt,
                text: post.text,
                attachments: attachments,
                delivery: SentMessageDelivery(id: post.id, post.delivery)
            )
            entry.date = max(post.sentAt, latest ?? post.sentAt)
            entries.append(entry)
        }
        return entries
    }

    /// Which entry each message on its way hands to its copy, keyed by the
    /// copy's own entry id: each send's stored message, and for each post the
    /// person's latest message in the room after it with its words and
    /// uploaded files, newest post first. A local room records a post as a
    /// room message and Jaz Cloud as a stored one.
    private static func copies(
        of sends: [LiveTurn], pending: [PendingGroupPost], messages: [ChatMessage],
        sentIdentities: [Int: UUID], events: [SessionEvent]
    ) -> [String: String] {
        var copies: [String: String] = [:]
        let stored = sends.storedCopies(in: messages, excluding: sentIdentities)
        for send in sends {
            if let index = stored[send.sendID] {
                copies[entryID(messages[index])] = send.entryID
            }
        }
        for post in pending.reversed() {
            let copy = events.last { event in
                guard let seq = event.seq, let room = event.roomMessage, room.isFromUser else {
                    return false
                }
                let files = (room.attachments ?? []).map(\.id)
                return seq > post.afterSeq &&
                    copies[entryID(event)] == nil &&
                    sameWords(room.text, post.text) &&
                    files == post.uploaded?.map(\.id)
            }
            if let copy {
                copies[entryID(copy)] = post.entryID
                continue
            }
            let message = messages.last { message in
                message.seq > post.afterSeq &&
                    message.role == "user" &&
                    copies[entryID(message)] == nil &&
                    sameWords(userText(message), post.text)
            }
            if let message {
                copies[entryID(message)] = post.entryID
            }
        }
        return copies
    }

    /// Whether the room recorded the words the person posted. It points
    /// each `[@Name]` at its bot, so a mention comes back as a link.
    private static func sameWords(_ recorded: String, _ posted: String) -> Bool {
        unlinkedMentions(recorded) == unlinkedMentions(posted)
    }

    private static func unlinkedMentions(_ text: String) -> String {
        text.trimmed.replacingOccurrences(of: #"\]\(bot:[^)]*\)"#, with: "]", options: .regularExpression)
    }

    private static func entryID(_ message: ChatMessage) -> String {
        "message:\(message.seq)"
    }

    private static func entryID(_ event: SessionEvent) -> String {
        event.liveMCPAppID ?? "\(event.sessionID):\(event.seq.map(String.init) ?? event.at)"
    }

    private static func markRuns(_ entries: inout [BotChatEntry]) {
        var lastDate: Date?
        for index in entries.indices {
            guard let date = entries[index].date else { continue }
            if lastDate.map({ date.timeIntervalSince($0) > pause }) ?? true {
                entries[index].time = date
            }
            lastDate = date
        }
        for index in entries.indices {
            let previous = index > 0 ? entries[index - 1] : nil
            let next = index + 1 < entries.count ? entries[index + 1] : nil
            entries[index].startsRun = entries[index].time != nil || !sameSpeaker(previous, entries[index])
            entries[index].endsRun = !sameSpeaker(entries[index], next) || next?.time != nil
        }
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

    private static func userText(_ message: ChatMessage) -> String {
        let blockText = message.blocks
            .filter { $0.type == "text" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return blockText.isEmpty ? message.content : blockText
    }
}

extension MessageAttachmentItem {
    nonisolated init(attachment: Attachment) {
        id = attachment.id
        name = attachment.name
        mimeType = attachment.mimeType
        size = attachment.size
        uri = attachment.uri
        serverPath = attachment.serverPath
    }
}
