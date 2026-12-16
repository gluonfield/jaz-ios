import Foundation
import Observation

struct PendingMessageFocus: Hashable, Sendable {
    var seq: Int
    var token = UUID()
}

/// A prompt and files for the new chat's composer to open on, as a plugin's
/// page hands them over.
struct NewChatDraft: Hashable, Sendable {
    var text: String
    var attachments: [AttachmentUpload] = []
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
        case projects
        case project(String)
        case newChat(projectPath: String?)
        case session(String)
        case appLibrary
        case publishedApp(String)
        case app(serverID: String, tool: String)
        case plugin(String)
        case bot(String)
    }

    /// The root the person chose last; it stays across launches.
    private(set) var home: Home

    /// The pages open above the root, the top one last.
    private(set) var path: [Route] = []

    /// Invoked synchronously right before navigating to a thread or bot chat so
    /// cached transcripts hydrate from SQLite before SwiftUI renders frame 1.
    @ObservationIgnored var onWillOpenThread: ((String) -> Void)?

    /// Invoked synchronously right before navigating to a project so cached
    /// project metadata hydrates from SQLite before frame 1.
    @ObservationIgnored var onWillOpenProject: ((String) -> Void)?

    /// The page on top, which the person sees. Setting one closes the rest.
    var route: Route? {
        get { path.last }
        set {
            switch newValue {
            case let .session(id), let .bot(id):
                onWillOpenThread?(id)
            case let .project(id):
                onWillOpenProject?(id)
            default:
                break
            }
            path = newValue.map { [$0] } ?? []
        }
    }

    struct PrimaryVoice: Identifiable {
        let id = UUID()
        var botID: String?
    }

    private(set) var primaryVoice: PrimaryVoice?
    var shortcutDictation: ShortcutBotDestination?

    func openPrimaryVoice(botID: String?) {
        if primaryVoice == nil {
            primaryVoice = PrimaryVoice(botID: botID)
        }
    }

    func resolvePrimaryVoice(_ id: UUID, botID: String) {
        guard primaryVoice?.id == id else { return }
        primaryVoice?.botID = botID
    }

    func closePrimaryVoice(_ id: UUID, returnTo botID: String?) {
        guard primaryVoice?.id == id else { return }
        primaryVoice = nil
        if let botID {
            showBot(botID)
        }
    }

    /// The session currently shown in the detail pane, if any. Canonical home
    /// for the route-unwrap that the thread lists used to each re-implement.
    var selectedSessionID: String? {
        if case let .session(selected) = route { return selected }
        return nil
    }

    var messageFocusRequests: [String: PendingMessageFocus] = [:]
    private(set) var newChatDraft: NewChatDraft?
    private(set) var newChatSpaceID: String?
    private var pendingVoiceSessions: Set<String> = []
    private(set) var voiceRequestVersion = 0
    private var pendingNamingBots: Set<String> = []
    private let defaults: UserDefaults
    private static let homeKey = "homeScreen"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Apps and Boards were roots once; either one stored opens on Chats.
        home = defaults.string(forKey: Self.homeKey).flatMap(Home.init) ?? .chats
    }

    /// Shows a root: whatever was open above the previous one closes.
    func showHome(_ next: Home) {
        home = next
        defaults.set(next.rawValue, forKey: Self.homeKey)
        route = nil
    }

    func selectSession(_ id: String, voice: Bool = false, messageSeq: Int? = nil) {
        if voice {
            pendingVoiceSessions.insert(id)
            voiceRequestVersion += 1
        }
        if let messageSeq {
            messageFocusRequests[id] = PendingMessageFocus(seq: messageSeq)
        }
        route = .session(id)
    }

    func showNewChat(projectPath: String? = nil, spaceID: String? = nil, draft: NewChatDraft? = nil) {
        newChatDraft = draft
        newChatSpaceID = spaceID?.trimmed.nilIfEmpty
        route = .newChat(projectPath: projectPath)
    }

    func takeNewChatDraft() -> NewChatDraft? {
        defer { newChatDraft = nil }
        return newChatDraft
    }

    func takeNewChatSpaceID() -> String? {
        defer { newChatSpaceID = nil }
        return newChatSpaceID
    }

    /// Opens the Artifacts library: the server's published apps and boards.
    func showAppLibrary() {
        route = .appLibrary
    }

    /// Opens a published app: a page, a document or a board. The Apps
    /// library, when open, stays beneath it to go back to.
    func showPublishedApp(_ id: String) {
        let library: [Route] = path.first == .appLibrary ? [.appLibrary] : []
        path = library + [.publishedApp(id)]
    }

    func showFeed() {
        route = .feed
    }

    func showAllThreads() {
        route = .allThreads
    }

    func showProjects() {
        route = .projects
    }

    func showProject(_ id: String) {
        onWillOpenProject?(id)
        let list: [Route] = path.first == .projects ? [.projects] : []
        path = list + [.project(id)]
    }

    func showApp(_ entry: MCPEntrypoint) {
        route = .app(serverID: entry.serverID, tool: entry.tool)
    }

    func showPlugin(_ name: String) {
        route = .plugin(name)
    }

    /// Opens a bot's chat; a bot just created opens on its name first.
    func showBot(_ id: String, naming: Bool = false, voice: Bool = false) {
        if voice {
            pendingVoiceSessions.insert(id)
            voiceRequestVersion += 1
        }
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

    func takePendingMessageFocus(for sessionID: String) -> PendingMessageFocus? {
        messageFocusRequests.removeValue(forKey: sessionID)
    }

    func clear() {
        shortcutDictation = nil
        primaryVoice = nil
        route = nil
        messageFocusRequests = [:]
        newChatDraft = nil
        newChatSpaceID = nil
        pendingVoiceSessions = []
        pendingNamingBots = []
    }
}
