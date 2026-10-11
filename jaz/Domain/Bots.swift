import Foundation

// A bot is a thread with a face; a group is a thread whose members are bots.
// The id is the backing thread's session id, so a bot's chat reads the
// ordinary session history and event stream.
nonisolated struct Bot: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var kind: String
    var name: String
    var avatar: BotAvatar
    /// The bot's place among the pins, from 1; absent when it is not pinned.
    var pinned: Int?
    var unread: Bool
    var status: String
    var preview: String?
    var updatedAt: String
    var agent: String?
    var model: String?
    var reasoningEffort: String?
    var members: [String]?
    /// The members taking a turn in a group.
    var working: [String]?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case name
        case avatar
        case pinned
        case unread
        case status
        case preview
        case updatedAt = "updated_at"
        case agent
        case model
        case reasoningEffort = "reasoning_effort"
        case members
        case working
    }

    var isGroup: Bool {
        kind == "group"
    }

    var isWorking: Bool {
        isGroup ? !(working ?? []).isEmpty : status == "running"
    }

    var updatedDate: Date? {
        ISODate.parse(updatedAt)
    }
}

nonisolated struct BotAvatar: Codable, Hashable, Sendable {
    var shape: BotShape
    var color: BotColor

    /// A random face skips the neutral white and gray, as the desktop does.
    static func random() -> BotAvatar {
        BotAvatar(
            shape: BotShape.allCases.randomElement() ?? .circle,
            color: BotColor.vivid.randomElement() ?? .teal
        )
    }

    /// A bot missing from the list, such as a deleted group member.
    static let missing = BotAvatar(shape: .circle, color: .gray)
}

nonisolated enum BotShape: String, CaseIterable, Codable, Sendable {
    case circle
    case blob
    case squircle
    case pill
    case triangle
    case hex
    case cloud
    case drop

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BotShape(rawValue: raw) ?? .circle
    }
}

nonisolated enum BotColor: String, CaseIterable, Codable, Sendable {
    case white
    case brown
    case red
    case orange
    case amber
    case green
    case teal
    case blue
    case purple
    case pink
    case gray

    static var vivid: [BotColor] {
        allCases.filter { $0 != .white && $0 != .gray }
    }

    /// Fills bright enough to carry dark eyes on both themes (desktop `BOT_COLORS`).
    var hex: UInt32 {
        switch self {
        case .white: 0xF4F4F5
        case .brown: 0xC08B5C
        case .red: 0xF45D5D
        case .orange: 0xF98C46
        case .amber: 0xF6C443
        case .green: 0x5BCB72
        case .teal: 0x37C6B4
        case .blue: 0x58A0F8
        case .purple: 0xA682F6
        case .pink: 0xF47FBF
        case .gray: 0xA3A3AD
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BotColor(rawValue: raw) ?? .gray
    }
}

nonisolated struct BotsResponse: Decodable, Sendable {
    var bots: [Bot]?
}

nonisolated struct CreateBotRequest: Encodable, Sendable {
    var name: String
    var avatar: BotAvatar
}

nonisolated struct CreateBotGroupRequest: Encodable, Sendable {
    var name: String
    var members: [String]
}

/// A partial update; absent fields stay as they are.
nonisolated struct BotPatch: Encodable, Hashable, Sendable {
    var name: String?
    var avatar: BotAvatar?
    var members: [String]?
    var agent: String?
    var model: String?
    var reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case name
        case avatar
        case members
        case agent
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

nonisolated struct BotPinsRequest: Encodable, Sendable {
    var ids: [String]
}

nonisolated struct GroupMessageRequest: Encodable, Sendable {
    var text: String
    var attachmentIDs: [String]

    enum CodingKeys: String, CodingKey {
        case text
        case attachmentIDs = "attachment_ids"
    }
}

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
}

struct BotActivityEvent: Codable, Hashable, Sendable {
    var kind: String
    var label: String
}

struct LoopCreatedEvent: Codable, Hashable, Sendable {
    var loopName: String

    enum CodingKeys: String, CodingKey {
        case loopName = "loop_name"
    }
}

// MARK: - Routines: loops a bot owns

nonisolated struct BotRoutine: Codable, Identifiable, Hashable, Sendable {
    struct Trigger: Codable, Hashable, Sendable {
        var kind: String
        var from: String?
        var subject: String?
    }

    var id: String
    var name: String
    var status: String
    var nextRunAt: String?
    var lastRunStatus: String?
    var trigger: Trigger?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case status
        case nextRunAt = "next_run_at"
        case lastRunStatus = "last_run_status"
        case trigger
    }

    var isPaused: Bool {
        status == "paused"
    }

    /// What starts the routine when an event does; nil for a schedule.
    var triggerText: String? {
        guard let trigger else { return nil }
        if trigger.kind == "webhook" { return "Webhook" }
        let sources = ["gmail": "Gmail", "whatsapp": "WhatsApp", "telegram": "Telegram", "slack": "Slack"]
        let source = sources[trigger.kind] ?? trigger.kind
        let from = trigger.from.map { " from \($0)" } ?? ""
        let place = trigger.kind == "slack" ? (trigger.subject.map { " in \($0)" } ?? "") : ""
        return "New \(source)\(from)\(place)"
    }
}

nonisolated struct BotRoutinesResponse: Decodable, Sendable {
    var loops: [BotRoutine]?
}

nonisolated struct RoutineStatusRequest: Encodable, Sendable {
    var status: String
}

// MARK: - The Bots list

nonisolated enum BotDirectory {
    /// Pinned bots in pin order, ties by name.
    static func pinned(_ bots: [Bot]) -> [Bot] {
        bots
            .filter { $0.pinned != nil }
            .sorted { lhs, rhs in
                let left = lhs.pinned ?? 0
                let right = rhs.pinned ?? 0
                if left != right { return left < right }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// Everything else, most recently active first.
    static func unpinned(_ bots: [Bot]) -> [Bot] {
        bots
            .filter { $0.pinned == nil }
            .sorted { lhs, rhs in
                let left = lhs.updatedDate ?? .distantPast
                let right = rhs.updatedDate ?? .distantPast
                if left != right { return left > right }
                return lhs.id > rhs.id
            }
    }

    /// The full pin list after pinning or unpinning one bot; pinning appends.
    static func pinOrder(_ bots: [Bot], setting id: String, pinned: Bool) -> [String] {
        let current = self.pinned(bots).map(\.id).filter { $0 != id }
        return pinned ? current + [id] : current
    }

    /// A group wears its first two members' faces, falling back to its own.
    static func avatars(for bot: Bot, in bots: [Bot]) -> [BotAvatar] {
        guard bot.isGroup else { return [bot.avatar] }
        let faces = (bot.members ?? []).compactMap { id in
            bots.first { $0.id == id }?.avatar
        }
        return faces.isEmpty ? [bot.avatar] : Array(faces.prefix(2))
    }

    /// A preview as plain text: links read as their labels, so a mention
    /// reads "@Name", and emphasis and code marks drop.
    static func plainPreview(_ text: String) -> String {
        let unlinked = text.replacingOccurrences(
            of: #"\[([^\]]*)\]\([^)]*\)"#,
            with: "$1",
            options: .regularExpression
        )
        return unlinked
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    /// A message with no block-level markdown fits a bubble sized to its text.
    static func isInlineMessage(_ text: String) -> Bool {
        if text.contains("$$") || text.contains("```") { return false }
        let blockLine = #"^\s*(#{1,6}\s|[-*+]\s|>|\||\d+[.)]\s)"#
        return !text.split(separator: "\n").contains { line in
            line.range(of: blockLine, options: .regularExpression) != nil
        }
    }

    /// The name as a mention label: brackets would end the markdown link early.
    static func mentionLabel(_ name: String) -> String {
        name
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

// MARK: - A bot's chat

nonisolated enum BotChatActivity: Hashable, Sendable {
    case messaged(String)
    case messageFrom(String)
    case inGroup(String)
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
    /// A bot's turn opens when the person speaks to it or an activity, such as
    /// a routine or another bot's message, starts work; messaging another bot
    /// does not.
    static func opensTurn(_ event: SessionEvent) -> Bool {
        if event.roomMessage?.speaker == "user" { return true }
        if let activity = event.botActivity { return activity.kind != "message_sent" }
        return false
    }

    static func build(messages: [ChatMessage], events: [SessionEvent]) -> BotChatLog {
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
                    let content: BotChatEntry.Content = room.speaker == "user"
                        ? .user(text: room.text, attachments: (room.attachments ?? []).map(MessageAttachmentItem.init(attachment:)))
                        : .bot(botID: room.botID, name: room.name, text: room.text)
                    entries.append(BotChatEntry(id: key, date: date, content: content))
                } else if let activity = event.botActivity {
                    let shown: BotChatActivity? = switch activity.kind {
                    case "message_sent": .messaged(activity.label)
                    case "message_received": .messageFrom(activity.label)
                    case "unreachable": .unreachable(activity.label)
                    default: nil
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

        var waiting = false
        for (id, index) in questionIndexes {
            guard case let .question(event, _) = entries[index].content else { continue }
            entries[index].content = .question(event: event, answer: answers[id])
            if !answers.keys.contains(id) {
                waiting = true
            }
        }

        let doing: String? = switch turnActivity?.kind {
        case "message_received": "working on \(turnActivity?.label ?? "")'s message"
        case "routine": "running \(turnActivity?.label ?? "")"
        default: nil
        }
        return BotChatLog(entries: entries, doing: doing, waiting: waiting)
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
