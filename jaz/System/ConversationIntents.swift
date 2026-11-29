import ActivityKit
import AppIntents
import Foundation

nonisolated struct ConversationEntity: AppEntity, Codable, Equatable {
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

struct TalkToJazIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Jaz"
    static let openAppWhenRun = false
    static let supportedModes: IntentModes = .background
    // Keep the existing Control Center action and saved shortcuts resolvable.
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: ExecutionTargets { .main }
    #endif

    // LiveActivityIntent routes the control to the app process on iOS 26.
    // The widget extension has no voice services and never starts recording.
    @MainActor static var startVoice: ((ContinuousClock.Instant) async throws -> Void)?

    @Parameter(title: "Destination", default: .primaryBot)
    var target: JazDestination

    @MainActor
    func perform() async throws -> some IntentResult {
        try await Self.startPrimaryVoice()
        return .result()
    }

    @MainActor
    static func startPrimaryVoice() async throws {
        let startedAt = ContinuousClock.now
        guard let startVoice else {
            throw TalkToJazUnavailable()
        }
        try await startVoice(startedAt)
    }
}

private struct TalkToJazUnavailable: LocalizedError {
    var errorDescription: String? { "Talk to Jaz could not reach the app’s voice service." }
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
        } else if let orphan = Activity<ConversationActivity>.activities.first(where: { $0.id == activityID }) {
            await orphan.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}
