import AppIntents
import Foundation

struct SendToPrimaryBotIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Message to Jaz"
    static let description = IntentDescription("Send text to the primary bot in your current Jaz workspace. Use the output of Dictate Text to send by voice.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Message", inputConnectionBehavior: .connectToPreviousIntentResult)
    var message: String

    @Dependency private var connection: ConnectionStore

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to Jaz")
    }

    init() {}

    init(message: String, connection: ConnectionStore) {
        self.message = message
        self.connection = connection
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = message.trimmed
        guard !text.isEmpty else { throw SendError.emptyMessage }
        guard let repository = await connection.restoredRepository() else {
            try Task.checkCancellation()
            throw APIError.missingRepository
        }
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        let bot = try await repository.primaryBot()
        try Task.checkCancellation()
        guard connection.repository === repository else { throw SendError.connectionChanged }
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let bot else { throw SendError.noPrimaryBot }
        try await repository.sendBackgroundMessage(sessionID: bot.id, text: text)
        return .result(dialog: "Sent to \(bot.name).")
    }

    private enum SendError: LocalizedError {
        case emptyMessage
        case noPrimaryBot
        case connectionChanged

        var errorDescription: String? {
            switch self {
            case .emptyMessage: "Enter or dictate a message to send."
            case .noPrimaryBot: "This Jaz workspace has no primary bot."
            case .connectionChanged: "The Jaz connection changed. Run the shortcut again."
            }
        }
    }
}
