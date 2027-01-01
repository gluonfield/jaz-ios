import BackgroundTasks
import Foundation
import UserNotifications

/// Both backends expose the latest successful completion separately from
/// updated_at. Renaming a thread, a cancellation or a tool update isn't a reply.
struct ConversationCompletion {
    let id: String
    let kind: String
    let title: String
    let date: Date
    var preview: String?

    static func threads(previous: [JazSession], current: [JazSession]) -> [Self] {
        let known = Dictionary(previous.lazy.map { ($0.id, $0.completedAt ?? "") }, uniquingKeysWith: { _, last in last })
        return current.compactMap { thread in
            guard !thread.isSourced, (thread.parentID ?? "").isEmpty, thread.archived != true,
                  thread.status == "idle", let prior = known[thread.id],
                  let date = advanced(from: prior, to: thread.completedAt) else { return nil }
            return Self(id: thread.id, kind: "chat", title: thread.displayTitle, date: date)
        }
    }

    static func bots(previous: [Bot], current: [Bot]) -> [Self] {
        let known = Dictionary(previous.lazy.map { ($0.id, $0.completedAt ?? "") }, uniquingKeysWith: { _, last in last })
        var members = Set((previous + current).filter(\.isGroup).flatMap { $0.working ?? [] })
        // A group reply and the member completion can be committed together
        // between polls, so neither list necessarily observed the running turn.
        for group in current where group.isGroup {
            guard let prior = known[group.id], let date = advanced(from: prior, to: group.completedAt) else { continue }
            let participants = Set(group.members ?? [])
            for bot in current where participants.contains(bot.id) && ISODate.time(bot.completedAt) == date {
                members.insert(bot.id)
            }
        }
        return current.compactMap { bot in
            guard bot.kind == "bot" || bot.isGroup, !members.contains(bot.id), !bot.isWorking, bot.waiting != true,
                  ["idle", "completed"].contains(bot.status), let prior = known[bot.id],
                  let date = advanced(from: prior, to: bot.completedAt) else { return nil }
            return Self(id: bot.id, kind: bot.kind, title: bot.name, date: date, preview: bot.preview)
        }
    }

    private static func advanced(from old: String?, to new: String?) -> Date? {
        guard new != old, let date = ISODate.time(new), date > (ISODate.time(old) ?? .distantPast) else { return nil }
        return date
    }

    /// The bot list already carries the latest reply, including a group
    /// speaker's name. Keep link labels and count whole characters.
    private var body: String {
        guard kind != "chat" else { return "Your thread finished." }
        // Both bot lists can shorten a reply in the middle of a Markdown
        // destination. Keep the label without showing the partial URL.
        let message = (preview ?? "").replacingOccurrences(
            of: #"!?\[([^\]]*)\]\([^)]*…$"#,
            with: "$1…",
            options: .regularExpression
        )
        let text = message.split(whereSeparator: \.isNewline).map { line in
            let markdown = String(line)
            guard let parsed = try? AttributedString(markdown: markdown) else {
                return BotDirectory.plainPreview(markdown)
            }
            return String(parsed.characters)
        }.joined(separator: " ")
        let plain = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !plain.isEmpty else { return "A reply is ready." }
        return plain.count > 140 ? String(plain.prefix(140)) + "…" : plain
    }

    func request(installation: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "JAZ_OPEN"
        content.userInfo = ["session_id": id, "kind": kind, "installation_id": installation]
        content.threadIdentifier = "\(installation):\(id)"
        return UNNotificationRequest(identifier: "completion:\(content.threadIdentifier):\(date.timeIntervalSince1970)", content: content, trigger: nil)
    }
}

enum CompletionRefresh {
    static let identifier = "jazresearch.jaz.completions"

    static func schedule(enabled: Bool) {
        guard SystemNotificationDelivery.current == .standard else { return }
        guard enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
