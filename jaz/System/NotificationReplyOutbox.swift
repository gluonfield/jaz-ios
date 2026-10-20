import Foundation

@MainActor
final class NotificationReplyOutbox {
    private let defaults: UserDefaults
    private let key = "jaz.notificationReplies"
    private var sending = Set<String>()

    private struct Reply: Codable {
        var id: String
        var server: String
        var sessionID: String
        var text: String
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var replies: [Reply] {
        get {
            guard let data = defaults.data(forKey: key) else {
                return []
            }
            return (try? JSONDecoder().decode([Reply].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: key)
        }
    }

    func begin(server: String, sessionID: String, text: String) -> String {
        let id = UUID().uuidString
        replies.append(Reply(id: id, server: server, sessionID: sessionID, text: text))
        sending.insert(id)
        return id
    }

    func finish(_ id: String, sent: Bool) {
        sending.remove(id)
        if sent {
            replies.removeAll { $0.id == id }
        }
    }

    func recover(server: String, preferences: AppPreferences) {
        var pending = replies
        for reply in pending where reply.server == server && !sending.contains(reply.id) {
            let previous = preferences.draft(for: reply.sessionID)
            preferences.setDraft([previous, reply.text].filter { !$0.isEmpty }.joined(separator: "\n\n"), for: reply.sessionID)
        }
        pending.removeAll { $0.server == server && !sending.contains($0.id) }
        replies = pending
    }
}
