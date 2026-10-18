import Foundation
import Observation

struct PendingMessageFocus: Hashable, Sendable {
    var seq: Int
    var token = UUID()
}

@MainActor
@Observable
final class NavigationStore {
    /// What the app's root shows: the person's chats or their bots.
    enum Home: String {
        case chats
        case bots
    }

    enum Route: Hashable {
        case feed
        case allThreads
        case newChat(projectPath: String?)
        case session(String)
        case app(serverID: String, tool: String)
        case bot(String)
    }

    /// The root the person chose last; it stays across launches.
    private(set) var home: Home
    var route: Route?

    /// The session currently shown in the detail pane, if any. Canonical home
    /// for the route-unwrap that the thread lists used to each re-implement.
    var selectedSessionID: String? {
        if case let .session(selected) = route { return selected }
        return nil
    }

    var messageFocusRequests: [String: PendingMessageFocus] = [:]
    private var pendingVoiceSessions: Set<String> = []
    private var pendingNamingBots: Set<String> = []
    private let defaults: UserDefaults
    private static let homeKey = "homeScreen"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        home = defaults.string(forKey: Self.homeKey).flatMap(Home.init) ?? .chats
    }

    /// Shows a root: whatever was open above the previous one closes.
    func showHome(_ next: Home) {
        home = next
        defaults.set(next.rawValue, forKey: Self.homeKey)
        route = nil
    }

    /// Closes what is open above the root.
    func returnHome() {
        route = nil
    }

    func selectSession(_ id: String, voice: Bool = false, messageSeq: Int? = nil) {
        if voice {
            pendingVoiceSessions.insert(id)
        }
        if let messageSeq {
            messageFocusRequests[id] = PendingMessageFocus(seq: messageSeq)
        }
        route = .session(id)
    }

    func showNewChat(projectPath: String? = nil) {
        route = .newChat(projectPath: projectPath)
    }

    func showFeed() {
        route = .feed
    }

    func showAllThreads() {
        route = .allThreads
    }

    func showApp(_ entry: MCPEntrypoint) {
        route = .app(serverID: entry.serverID, tool: entry.tool)
    }

    func showBots() {
        showHome(.bots)
    }

    /// Opens a bot's chat; a bot just created opens on its name first.
    func showBot(_ id: String, naming: Bool = false) {
        if naming {
            pendingNamingBots.insert(id)
        }
        route = .bot(id)
    }

    func takePendingVoice(for sessionID: String) -> Bool {
        pendingVoiceSessions.remove(sessionID) != nil
    }

    func takePendingNaming(for botID: String) -> Bool {
        pendingNamingBots.remove(botID) != nil
    }

    /// Whether the bot was just created and still waits to be named.
    func isNamingPending(_ botID: String) -> Bool {
        pendingNamingBots.contains(botID)
    }

    func takePendingMessageFocus(for sessionID: String) -> PendingMessageFocus? {
        messageFocusRequests.removeValue(forKey: sessionID)
    }

    func clear() {
        route = nil
        messageFocusRequests = [:]
        pendingVoiceSessions = []
        pendingNamingBots = []
    }
}
