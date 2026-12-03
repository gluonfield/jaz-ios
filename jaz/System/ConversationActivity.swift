import ActivityKit
import Foundation

/// A voice call with a bot or chat. Finished work is announced by
/// notifications alone, so nothing else of a conversation has an activity.
nonisolated struct ConversationActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Status: String, Codable {
            case connecting, reconnecting, listening, muted, working, ending, error

            var canMute: Bool {
                self == .listening || self == .muted || self == .working || self == .reconnecting
            }

            var canEnd: Bool {
                self == .connecting || canMute
            }

            var showsLoadingIndicator: Bool {
                self == .connecting || self == .reconnecting
            }
        }

        var status: Status
        var detail: String
        /// When the call began listening; its activity counts up from here.
        var startedAt: Date?
    }

    var conversationID: String
    var title: String
    var kind: String
    var installationID: String
    /// The bot's face, as `ActivityAvatar` names it; a chat has none.
    var avatar: String?

    var url: URL? {
        var components = URLComponents()
        components.scheme = "jaz"
        components.host = kind == "bot" ? "bots" : "sessions"
        components.path = "/\(conversationID)"
        components.queryItems = [
            URLQueryItem(name: "installation", value: installationID),
            URLQueryItem(name: "voice", value: "1")
        ]
        return components.url
    }
}
