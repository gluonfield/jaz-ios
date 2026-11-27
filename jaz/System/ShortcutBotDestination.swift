import Foundation

struct ShortcutBotDestination: Identifiable {
    let id = UUID()
    let name: String
    let workspace: ShortcutBotWorkspace
    let botID: String
    let isGroup: Bool

    @MainActor
    func send(_ text: String, using connection: ConnectionStore) async throws {
        let message = text.trimmed
        guard !message.isEmpty else { throw ShortcutBotError.emptyMessage }
        try Task.checkCancellation()
        try connection.validateShortcutWorkspace(workspace, forWriting: true)
        if isGroup {
            try await workspace.repository.postGroupMessage(
                groupID: botID, request: GroupMessageRequest(text: message, attachmentIDs: [])
            )
        } else {
            try await workspace.repository.sendBackgroundMessage(sessionID: botID, text: message)
        }
    }
}

struct ShortcutBotWorkspace {
    let endpoint: SavedEndpoint
    let scope: UUID
    let repository: any SessionRepository
    let requiresActiveConnection: Bool
}

enum ShortcutBotError: LocalizedError {
    case emptyMessage
    case noPrimaryBot
    case noBots
    case botUnavailable
    case connectionChanged

    var errorDescription: String? {
        switch self {
        case .emptyMessage: "Enter or dictate a message to send."
        case .noPrimaryBot: "This Jaz workspace has no primary bot."
        case .noBots: "No Jaz bots are available."
        case .botUnavailable: "This bot is unavailable. Choose a bot in the shortcut again."
        case .connectionChanged: "The Jaz connection changed. Run the shortcut again."
        }
    }
}
