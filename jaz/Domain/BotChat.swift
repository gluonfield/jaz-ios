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

struct BotActivityEvent: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case routine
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
            self = Kind(rawValue: raw) ?? .other
        }
    }

    var kind: Kind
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

    var isFromUser: Bool {
        if case .user = content { return true }
        return false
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

    /// The titles of a bot's side chats that are still running, from the
    /// thread's child snapshots and the latest of their events.
    static func runningSideChats(of botID: String, children: [ACPJobSnapshot], events: [SessionEvent]) -> [String] {
        var threads: [String: (title: String, state: String)] = [:]
        for child in children {
            threads[child.id] = (child.title ?? child.slug, child.state)
        }
        for event in events where event.type == "acp" {
            guard let acp = event.acp, acp.parentID == botID, acp.id != botID else { continue }
            threads[acp.id] = (acp.title ?? acp.slug, acp.state)
        }
        return threads.values
            .filter { ["", "running", "starting"].contains($0.state.lowercased()) }
            .map(\.title)
            .sorted()
    }

    static func build(messages: [ChatMessage], events: [SessionEvent], hello: BotChatEntry? = nil) -> BotChatLog {
        enum Item {
            case message(ChatMessage)
            case event(SessionEvent)
        }
        var items: [(date: Date?, index: Int, item: Item)] = []
        for message in messages where message.role == "user" {
            items.append((ISODate.parse(message.createdAt), items.count, .message(message)))
        }
        for event in events {
            items.append((ISODate.parse(event.at), items.count, .event(event)))
        }
        items.sort { lhs, rhs in
            let left = lhs.date ?? .distantPast
            let right = rhs.date ?? .distantPast
            if left != right { return left < right }
            return lhs.index < rhs.index
        }

        var entries: [BotChatEntry] = []
        var questionIndexes: [String: Int] = [:]
        var answers: [String: ACPPermission] = [:]
        var turnActivity: BotActivityEvent?

        for (date, _, item) in items {
            switch item {
            case let .message(message):
                entries.append(BotChatEntry(
                    id: "message:\(message.seq)",
                    date: date,
                    content: .user(
                        text: userText(message),
                        attachments: message.blocks
                            .filter { $0.type == "attachment" }
                            .map(MessageAttachmentItem.init(block:))
                    )
                ))
                turnActivity = nil
            case let .event(event):
                let key = "\(event.sessionID):\(event.seq.map(String.init) ?? event.at)"
                if opensTurn(event) {
                    turnActivity = event.botActivity
                }
                if let room = event.roomMessage {
                    let content: BotChatEntry.Content = room.isFromUser
                        ? .user(text: room.text, attachments: (room.attachments ?? []).map(MessageAttachmentItem.init(attachment:)))
                        : .bot(botID: room.botID, name: room.name, text: room.text)
                    entries.append(BotChatEntry(id: key, date: date, content: content))
                } else if let activity = event.botActivity {
                    let shown: BotChatActivity? = switch activity.kind {
                    case .messageSent: .messaged(activity.label)
                    case .messageReceived: .messageFrom(activity.label)
                    case .unreachable: .unreachable(activity.label)
                    case .routine, .fileChanged, .fileEdited, .other: nil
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
            }
        }

        if let hello {
            entries.insert(hello, at: 0)
            questionIndexes = questionIndexes.mapValues { $0 + 1 }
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
