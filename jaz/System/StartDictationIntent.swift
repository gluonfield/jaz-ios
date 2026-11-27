import AppIntents

struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Dictation"
    static let description = IntentDescription("Open Jaz and dictate a message to a bot. Leave Bot unset to use your primary bot, or choose Ask Each Time.")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Bot", requestValueDialog: "Which Jaz bot?")
    var bot: BotEntity?

    @Dependency private var connection: ConnectionStore
    @Dependency private var navigation: NavigationStore

    static var parameterSummary: some ParameterSummary {
        Summary("Start dictation to \(\.$bot)")
    }

    init() {}

    init(bot: BotEntity? = nil, connection: ConnectionStore, navigation: NavigationStore) {
        self.bot = bot
        self.connection = connection
        self.navigation = navigation
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard navigation.shortcutDictation == nil else { throw ShortcutBotError.dictationAlreadyOpen }
        let selection = try await $bot.shortcutBot(in: connection)
        let destination = try await connection.resolveShortcutBot(selection)
        try Task.checkCancellation()
        guard navigation.shortcutDictation == nil else { throw ShortcutBotError.dictationAlreadyOpen }
        navigation.shortcutDictation = destination
        return .result()
    }
}
