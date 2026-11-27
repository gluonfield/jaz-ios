import AppIntents
import Foundation

struct SendToPrimaryBotIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Message to Jaz"
    static let description = IntentDescription("Send text to a Jaz bot. Leave Bot unset to use your primary bot, or choose Ask Each Time. The message can come from Dictate Text.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Message", inputConnectionBehavior: .connectToPreviousIntentResult)
    var message: String

    @Parameter(title: "Bot", requestValueDialog: "Which Jaz bot?")
    var bot: BotEntity?

    @Dependency private var connection: ConnectionStore

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$bot)")
    }

    init() {}

    init(message: String, bot: BotEntity? = nil, connection: ConnectionStore) {
        self.message = message
        self.bot = bot
        self.connection = connection
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = message.trimmed
        guard !text.isEmpty else { throw ShortcutBotError.emptyMessage }
        let selection = try await $bot.shortcutBot(in: connection)
        let destination = try await connection.resolveShortcutBot(selection)
        try await connection.sendShortcutMessage(text, to: destination)
        return .result(dialog: "Sent to \(destination.name).")
    }
}
