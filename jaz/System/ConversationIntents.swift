import ActivityKit
import AppIntents
import Foundation

nonisolated struct ConversationEntity: AppEntity, Codable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Conversation")
    static let defaultQuery = ConversationQuery()

    var conversationID: String
    var title: String
    var kind: String
    var installationID: String

    var id: String {
        "\(installationID):\(conversationID)"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: kind == "bot" ? "Bot" : "Chat")
    }
}

nonisolated struct ConversationQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ConversationEntity] {
        SystemActionStore.conversations.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ConversationEntity] {
        SystemActionStore.conversations
    }
}

nonisolated enum SystemActionStore {
    static let suite = "group.jazresearch.jaz"
    static let requested = Notification.Name("jaz.systemActionRequested")

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suite) ?? .standard
    }

    static var conversations: [ConversationEntity] {
        get {
            guard let data = defaults.data(forKey: "conversations") else {
                return []
            }
            return (try? JSONDecoder().decode([ConversationEntity].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "conversations")
        }
    }

    static func request(conversation: ConversationEntity?, voice: Bool) {
        var components = URLComponents()
        components.scheme = "jaz"
        components.host = conversation.map { $0.kind == "bot" ? "bots" : "sessions" } ?? "assistant"
        components.path = conversation.map { "/\($0.conversationID)" } ?? ""
        components.queryItems = [URLQueryItem(name: "voice", value: voice ? "1" : "0")]
        if let conversation {
            components.queryItems?.append(URLQueryItem(name: "installation", value: conversation.installationID))
        }
        defaults.set(components.string, forKey: "pendingAction")
        NotificationCenter.default.post(name: requested, object: nil)
    }

    static func takeRequest(matching predicate: (URL) -> Bool = { _ in true }) -> URL? {
        guard let value = defaults.string(forKey: "pendingAction") else {
            return nil
        }
        let url = URL(string: value)
        if let url, !predicate(url) { return nil }
        defaults.removeObject(forKey: "pendingAction")
        return url
    }
}

nonisolated enum JazDestination: String, AppEnum {
    case primaryBot

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Destination")
    static let caseDisplayRepresentations: [JazDestination: DisplayRepresentation] = [
        .primaryBot: DisplayRepresentation(title: "Primary Bot")
    ]
}

struct TalkToJazIntent: OpenIntent {
    static let title: LocalizedStringResource = "Talk to Jaz"
    static let supportedModes: IntentModes = .foreground
    // Keep the existing Control Center action and saved shortcuts resolvable.
    static let isDiscoverable = false

    @Parameter(title: "Destination", default: .primaryBot)
    var target: JazDestination

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemActionStore.request(conversation: nil, voice: true)
        return .result()
    }
}

struct StartJazVoiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Jaz"
    static let description = IntentDescription("Start live voice with the primary bot, or open its chat when voice is unavailable.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemActionStore.request(conversation: nil, voice: true)
        return .result()
    }
}

struct OpenJazIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Primary Bot"
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemActionStore.request(conversation: nil, voice: false)
        return .result()
    }
}

struct TalkToConversationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Talk to Conversation"
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Conversation")
    var target: ConversationEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemActionStore.request(conversation: target, voice: true)
        return .result()
    }
}

nonisolated enum VoiceActivityCommand: String, AppEnum {
    case toggleMute, end

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Voice Control")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .toggleMute: "Toggle Microphone",
        .end: "End Voice"
    ]
}

struct ControlJazVoiceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control Jaz Voice"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    @MainActor private static var handlers: [String: (VoiceActivityCommand) -> Void] = [:]

    @Parameter(title: "Live Activity")
    var activityID: String

    @Parameter(title: "Action")
    var command: VoiceActivityCommand

    init() {}

    init(activityID: String, command: VoiceActivityCommand) {
        self.activityID = activityID
        self.command = command
    }

    @MainActor
    static func setHandler(for activityID: String, _ handler: ((VoiceActivityCommand) -> Void)?) {
        handlers[activityID] = handler
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let handler = Self.handlers[activityID] {
            handler(command)
        } else if let orphan = Activity<ConversationActivity>.activities.first(where: {
            $0.id == activityID && $0.attributes.mode == "voice"
        }) {
            await orphan.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}

struct JazShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartJazVoiceIntent(),
            phrases: ["Talk to \(.applicationName)"],
            shortTitle: "Talk to Jaz",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: OpenJazIntent(),
            phrases: ["Open my bot in \(.applicationName)"],
            shortTitle: "Open Primary Bot",
            systemImageName: "bubble.left"
        )
    }
}
