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

    /// What a bot's dot says, most pressing first.
    enum Indicator {
        case working
        case failed
        case unread
    }

    var indicator: Indicator? {
        if isWorking { return .working }
        if status == "error" { return .failed }
        return unread ? .unread : nil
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

    /// A last run worth saying: one in progress or one that failed.
    enum LastRun {
        case running
        case failed
    }

    var lastRun: LastRun? {
        switch lastRunStatus {
        case "running": .running
        case "failed", "error": .failed
        default: nil
        }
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
