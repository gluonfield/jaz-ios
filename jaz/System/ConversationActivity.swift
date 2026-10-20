import ActivityKit
import Foundation

nonisolated struct ConversationActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var detail: String
    }

    var conversationID: String
    var title: String
    var kind: String
    var mode: String
    var installationID: String

    var url: URL? {
        var components = URLComponents()
        components.scheme = "jaz"
        components.host = kind == "bot" ? "bots" : "sessions"
        components.path = "/\(conversationID)"
        components.queryItems = [URLQueryItem(name: "installation", value: installationID)]
        if mode == "voice" {
            components.queryItems?.append(URLQueryItem(name: "voice", value: "1"))
        }
        return components.url
    }
}
