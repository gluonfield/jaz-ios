import Foundation

nonisolated struct VoiceBot: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let avatar: BotAvatar

    init(_ bot: Bot) {
        id = bot.id
        name = bot.name
        avatar = bot.avatar
    }
}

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
    /// The person's main bot, which cannot be deleted.
    var main: Bool?
    var unread: Bool
    var status: String
    var preview: String?
    /// Absent from servers that predate it.
    var createdAt: String?
    var completedAt: String?
    var updatedAt: String
    var agent: String?
    var model: String?
    var reasoningEffort: String?
    var members: [String]?
    /// The members taking a turn in a group.
    var working: [String]?
    /// The bot's thread holds a question or plan decision for the person.
    var waiting: Bool?
    /// The bot's turn is under way and has called no tool yet.
    var thinking: Bool?
    /// The bot's routines wait for the person to come back.
    var away: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case name
        case avatar
        case pinned
        case main
        case unread
        case status
        case preview
        case createdAt = "created_at"
        case completedAt = "completed_at"
        case updatedAt = "updated_at"
        case agent
        case model
        case reasoningEffort = "reasoning_effort"
        case members
        case working
        case waiting
        case thinking
        case away
    }

    init(
        id: String,
        kind: String,
        name: String,
        avatar: BotAvatar,
        pinned: Int? = nil,
        main: Bool? = nil,
        unread: Bool = false,
        status: String = "idle",
        preview: String? = nil,
        createdAt: String? = nil,
        completedAt: String? = nil,
        updatedAt: String = "",
        agent: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        members: [String]? = nil,
        working: [String]? = nil,
        waiting: Bool? = nil,
        thinking: Bool? = nil,
        away: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.avatar = avatar
        self.pinned = pinned
        self.main = main
        self.unread = unread
        self.status = status
        self.preview = preview
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.updatedAt = updatedAt
        self.agent = agent
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.members = members
        self.working = working
        self.waiting = waiting
        self.thinking = thinking
        self.away = away
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "bot"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Bot"
        avatar = (try? container.decodeIfPresent(BotAvatar.self, forKey: .avatar)) ?? .defaultCloud
        let rawPinned = try container.decodeIfPresent(Int.self, forKey: .pinned)
        pinned = rawPinned.flatMap { $0 > 0 ? $0 : nil }
        main = try container.decodeIfPresent(Bool.self, forKey: .main)
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        preview = try container.decodeIfPresent(String.self, forKey: .preview)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? createdAt ?? ""
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        members = try container.decodeIfPresent([String].self, forKey: .members)
        working = try container.decodeIfPresent([String].self, forKey: .working)
        waiting = try container.decodeIfPresent(Bool.self, forKey: .waiting)
        thinking = try container.decodeIfPresent(Bool.self, forKey: .thinking)
        away = try container.decodeIfPresent(Bool.self, forKey: .away)
    }

    var isGroup: Bool {
        kind == "group"
    }

    var isMain: Bool {
        main == true
    }

    var isWorking: Bool {
        isGroup ? !(working ?? []).isEmpty : status == "running"
    }

    /// What the bot's face acts out, as the desktop's `botMood`: waiting on the
    /// person wins over working, and a working or failed bot shows that even
    /// while its routines wait for the person to come back.
    var mood: BotMood {
        if waiting == true {
            return .waiting
        }
        if isWorking {
            return thinking == true ? .thinking : .working
        }
        if status == "error" {
            return .failed
        }
        return away == true ? .away : .idle
    }

    /// What a dot beside the face says. A question waiting on the person
    /// always gets one, as do an unread reply and a failure; work gets one only
    /// when the face holds still and cannot show it.
    enum Indicator {
        case waiting
        case working
        case failed
        case unread
    }

    func indicator(faceMoves: Bool) -> Indicator? {
        let mood = mood
        if mood == .waiting {
            return .waiting
        }
        if mood.isBusy && !faceMoves {
            return .working
        }
        if status == "error" {
            return .failed
        }
        return unread ? .unread : nil
    }

    var updatedDate: Date? {
        ISODate.parse(updatedAt)
    }

    /// When the bot came to be, for its hello; servers without creation times
    /// give its last update.
    var bornAt: Date? {
        createdAt.flatMap(ISODate.parse) ?? updatedDate
    }

    /// Applies an optimistic partial update locally while the server request is
    /// in flight. Changing `agent` without specifying a replacement model or
    /// reasoning effort clears the previous agent's values so pickers reflect
    /// the new agent's defaults immediately.
    func applying(_ patch: BotPatch) -> Bot {
        var updated = self
        if let name = patch.name {
            updated.name = name
        }
        if let avatar = patch.avatar {
            updated.avatar = avatar
        }
        if let members = patch.members {
            updated.members = members
        }
        if let agent = patch.agent {
            let changedAgent = updated.agent != agent
            updated.agent = agent
            if changedAgent {
                if patch.model == nil {
                    updated.model = nil
                }
                if patch.reasoningEffort == nil {
                    updated.reasoningEffort = nil
                }
            }
        }
        if let model = patch.model {
            updated.model = model
        }
        if let reasoningEffort = patch.reasoningEffort {
            updated.reasoningEffort = reasoningEffort
        }
        return updated
    }
}

nonisolated enum BotMood: Hashable, Sendable {
    case idle
    /// Working, with no tool called yet.
    case thinking
    case working
    case waiting
    case failed
    case away

    var isBusy: Bool {
        self == .working || self == .thinking
    }
}

nonisolated struct BotAvatar: Codable, Hashable, Sendable {
    var shape: BotShape
    var color: BotColor

    enum CodingKeys: String, CodingKey {
        case shape
        case color
    }

    init(shape: BotShape, color: BotColor) {
        self.shape = shape
        self.color = color
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shape = (try? container.decodeIfPresent(BotShape.self, forKey: .shape)) ?? .circle
        color = (try? container.decodeIfPresent(BotColor.self, forKey: .color)) ?? .teal
    }

    /// A random face skips the neutral white and gray, as the desktop does.
    static func random() -> BotAvatar {
        BotAvatar(
            shape: BotShape.allCases.randomElement() ?? .circle,
            color: BotColor.vivid.randomElement() ?? .teal
        )
    }

    /// Default face for Cloud bots created with an empty `{}` avatar.
    static let defaultCloud = BotAvatar(shape: .circle, color: .teal)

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

// MARK: - The Bots list

nonisolated enum BotDirectory {
    static func primary(in bots: [Bot]) -> Bot? {
        bots.first { $0.isMain && !$0.isGroup }
    }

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
        byActivity(bots.filter { $0.pinned == nil })
    }

    /// Bots a group can include, pinned or not, most recently active first.
    static func groupCandidates(_ bots: [Bot], excluding members: [String] = []) -> [Bot] {
        byActivity(bots.filter { !$0.isGroup && !members.contains($0.id) })
    }

    private static func byActivity(_ bots: [Bot]) -> [Bot] {
        bots.sorted { lhs, rhs in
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

    /// The bot list, VoiceOver and completion notifications share the same
    /// one-line reply. Either backend may clip it inside a link destination.
    static func plainPreview(_ text: String) -> String {
        let message = text.replacingOccurrences(
            of: #"!?\[([^\]]*)\]\([^)]*…$"#,
            with: "$1…",
            options: .regularExpression
        )
        let lines = message.split(whereSeparator: \.isNewline).map { line in
            let markdown = String(line)
            guard let parsed = try? AttributedString(markdown: markdown) else { return markdown }
            return String(parsed.characters)
        }
        return lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A group mentions its members; a bot can mention any other bot.
    static func mentionCandidates(for bot: Bot, in bots: [Bot]) -> [Bot] {
        guard bot.isGroup else {
            return bots.filter { !$0.isGroup && $0.id != bot.id }
        }
        return (bot.members ?? []).compactMap { id in bots.first { $0.id == id } }
    }

    /// A mention links to a bot through this target, as on desktop.
    static func target(for id: String) -> String {
        "bot:\(id)"
    }

    static func botID(fromTarget target: String) -> String? {
        guard target.hasPrefix("bot:"), target.count > 4 else { return nil }
        return String(target.dropFirst(4))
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
