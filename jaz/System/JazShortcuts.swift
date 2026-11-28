import AppIntents

// The actions Shortcuts, Siri and the Action Button offer. They and their
// provider belong to the app alone: the widget extension shares only the
// intents its own buttons run, because a second provider there registers
// every shortcut twice.

struct StartJazVoiceIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Jaz"
    static let description = IntentDescription("Talk to your primary bot in the Dynamic Island without opening Jaz.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Dependency private var voice: LiveVoiceStore

    init() {}

    init(voice: LiveVoiceStore) {
        self.voice = voice
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await voice.startPrimaryBot {
            try await continueInForeground(alwaysConfirm: false)
        }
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

struct JazShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Start dictation in \(.applicationName)",
                "Start \(.applicationName) dictation",
                "Dictate to \(.applicationName)"
            ],
            shortTitle: "Start Dictation",
            systemImageName: "mic"
        )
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
