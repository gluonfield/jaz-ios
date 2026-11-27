import AppIntents

struct SendToPrimaryBotIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Message to Jaz"
    static let description = IntentDescription("Send text to the primary bot in your current Jaz workspace. Use the output of Dictate Text to send by voice.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Message", inputConnectionBehavior: .connectToPreviousIntentResult)
    var message: String

    @Dependency private var system: SystemIntegrationStore

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to Jaz")
    }

    init() {}

    init(message: String, system: SystemIntegrationStore) {
        self.message = message
        self.system = system
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bot = try await system.sendToPrimaryBot(message)
        return .result(dialog: "Sent to \(bot.name).")
    }
}
