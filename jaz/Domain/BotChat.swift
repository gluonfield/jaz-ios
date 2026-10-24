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
    }

    var id: String
    var date: Date?
    var content: Content
    /// A time mark above the entry: on the first one and after a pause.
    var time: Date?
    /// Consecutive messages from one speaker form a run; a time mark ends it.
    var startsRun = true
    var endsRun = true
    /// The local send time drives the entrance, independently of the saved
    /// message's date and the position of a post whose files still upload.
    var localSentAt: Date?

    /// A message the person sent, shown as the chat will show it once its
    /// thread has it.
    static func sent(id: String, at date: Date, text: String, attachments: [MessageAttachmentItem]) -> BotChatEntry {
        BotChatEntry(id: id, date: date, content: .user(text: text, attachments: attachments), localSentAt: date)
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
/// jumps nor shows twice.
struct PendingGroupPost: Hashable {
    var id = UUID()
    var text: String
    var attachments: [AttachmentUpload]
    var sentAt: Date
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
        "live:\(sendID.uuidString)"
    }
}

struct BotChatLog: Hashable, Sendable {
    var entries: [BotChatEntry] = []
    /// What the latest turn has the bot doing, when an activity started it.
    var doing: String?
    /// A bot held on the user's answer to its question is waiting, not working.
    var waiting = false
}

// A bot's chat, read from its thread in one pass, as the desktop `botChat`:
// what people typed, what bots sent with send_message, questions with their
// answers, and activity rows. Narration, reasoning and tool calls stay private.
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

    /// `live` is a message being sent to the bot and `pending` are posts on
    /// their way to a group. Each is an entry like any other until its copy
    /// reaches the thread, and the copy then takes over that entry, so the
    /// message neither moves nor shows twice.
    static func build(
        messages: [ChatMessage],
        events: [SessionEvent],
        live: LiveTurn? = nil,
        pending: [PendingGroupPost] = [],
        hello: BotChatEntry? = nil
    ) -> BotChatLog {
        enum Item {
            case message(ChatMessage)
            case event(SessionEvent)
            case sent(BotChatEntry)
        }
        let takenOver = copies(of: live, pending: pending, messages: messages, events: events)
        var items: [(date: Date?, index: Int, item: Item)] = []
        for message in messages where message.role == "user" {
            items.append((ISODate.parse(message.createdAt), items.count, .message(message)))
        }
        for event in events {
            items.append((ISODate.parse(event.at), items.count, .event(event)))
        }
        let latest = items.compactMap(\.date).max()
        let sent = sentEntries(live: live, pending: pending, after: latest)
        let sentByID = Dictionary(uniqueKeysWithValues: sent.map { ($0.id, $0) })
        for entry in sent where !takenOver.values.contains(entry.id) {
            items.append((entry.date, items.count, .sent(entry)))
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
                let id = entryID(message)
                let sent = takenOver[id].flatMap { sentByID[$0] }
                entries.append(BotChatEntry(
                    id: sent?.id ?? id,
                    date: date,
                    content: .user(
                        text: userText(message),
                        attachments: message.blocks
                            .filter { $0.type == "attachment" }
                            .map(MessageAttachmentItem.init(block:))
                    ),
                    localSentAt: sent?.localSentAt
                ))
                turnActivity = nil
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
                    entries.append(BotChatEntry(id: sent?.id ?? key, date: date, content: content, localSentAt: sent?.localSentAt))
                } else if let activity = event.botActivity {
                    let shown: BotChatActivity? = switch activity.kind {
                    case .messageSent: .messaged(activity.label)
                    case .messageReceived: .messageFrom(activity.label)
                    case .unreachable: .unreachable(activity.label)
                    case .routine, .commitment, .sideChat, .fileChanged, .fileEdited, .other: nil
                    }
                    if let shown {
                        entries.append(BotChatEntry(id: key, date: date, content: .activity(shown)))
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
            case let .sent(entry):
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

    /// The messages on their way, as entries. A send is dated when it was
    /// sent; a post sorts after all the chat has (`latest`), as the room dates
    /// its copy when the post arrives there, after its files.
    private static func sentEntries(live: LiveTurn?, pending: [PendingGroupPost], after latest: Date?) -> [BotChatEntry] {
        var entries: [BotChatEntry] = []
        if let live {
            let attachments = live.attachments.map(MessageAttachmentItem.init(live:))
            entries.append(.sent(id: live.entryID, at: live.at, text: live.user, attachments: attachments))
        }
        for post in pending {
            let attachments = post.uploaded?.map(MessageAttachmentItem.init(attachment:)) ?? post.attachments.map { upload in
                MessageAttachmentItem(live: LiveAttachment(id: upload.id, name: upload.name, mimeType: upload.mimeType, size: upload.size, uploading: true))
            }
            var entry = BotChatEntry.sent(id: post.entryID, at: post.sentAt, text: post.text, attachments: attachments)
            entry.date = max(post.sentAt, latest ?? post.sentAt)
            entries.append(entry)
        }
        return entries
    }

    /// Which entry each message on its way hands to its copy, keyed by the
    /// copy's own entry id: the send's stored message, and for each post the
    /// person's latest room message after it with its text and uploaded
    /// files, newest post first.
    private static func copies(of live: LiveTurn?, pending: [PendingGroupPost], messages: [ChatMessage], events: [SessionEvent]) -> [String: String] {
        var copies: [String: String] = [:]
        if let live, let index = live.storedIndex(in: messages) {
            copies[entryID(messages[index])] = live.entryID
        }
        for post in pending.reversed() {
            let copy = events.last { event in
                guard let seq = event.seq, let room = event.roomMessage, room.isFromUser else {
                    return false
                }
                let files = (room.attachments ?? []).map(\.id)
                return seq > post.afterSeq &&
                    copies[entryID(event)] == nil &&
                    room.text.trimmed == post.text.trimmed &&
                    files == post.uploaded?.map(\.id)
            }
            if let copy {
                copies[entryID(copy)] = post.entryID
            }
        }
        return copies
    }

    private static func entryID(_ message: ChatMessage) -> String {
        "message:\(message.seq)"
    }

    private static func entryID(_ event: SessionEvent) -> String {
        "\(event.sessionID):\(event.seq.map(String.init) ?? event.at)"
    }

    /// A message with no block-level markdown fits a bubble sized to its text.
    static func isInlineMessage(_ text: String) -> Bool {
        if text.contains("$$") || text.contains("```") { return false }
        let blockLine = #"^\s*(#{1,6}\s|[-*+]\s|>|\||\d+[.)]\s)"#
        return !text.split(separator: "\n").contains { line in
            line.range(of: blockLine, options: .regularExpression) != nil
        }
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
