import AppIntents

/// Records to a bot without opening Jaz. The recording shows in the Dynamic
/// Island; tapping it opens the bot's chat to stop or send it. iOS allows a
/// recording outside the app only behind a Live Activity, and only a Live
/// Activity intent may start one there.
struct StartDictationIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Dictation"
    static let description = IntentDescription("Record a message to a bot without opening Jaz. Tap the recording in the Dynamic Island to stop or send it in the bot's chat. Leave Bot unset to use your primary bot, or choose Ask Each Time.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Bot", requestValueDialog: "Which Jaz bot?")
    var bot: BotEntity?

    @Dependency private var connection: ConnectionStore
    @Dependency private var dictation: BotDictationStore

    static var parameterSummary: some ParameterSummary {
        Summary("Start dictation to \(\.$bot)")
    }

    init() {}

    init(bot: BotEntity? = nil, connection: ConnectionStore, dictation: BotDictationStore) {
        self.bot = bot
        self.connection = connection
        self.dictation = dictation
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard dictation.recording == nil else { throw ShortcutBotError.dictationAlreadyOpen }
        let selection = try await $bot.shortcutBot(in: connection)
        let destination = try await connection.resolveShortcutBot(selection)
        try Task.checkCancellation()
        try await dictation.start(destination) {
            try await continueInForeground(alwaysConfirm: false)
        }
        return .result()
    }
}
