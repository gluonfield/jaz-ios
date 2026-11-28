import Foundation

nonisolated struct ShortcutBotID: Hashable, Sendable {
    let scope: UUID
    let botID: String

    init(scope: UUID, botID: String) {
        self.scope = scope
        self.botID = botID
    }

    init?(_ identifier: String) {
        let parts = identifier.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let scope = UUID(uuidString: String(parts[0])), !parts[1].isEmpty else { return nil }
        self.init(scope: scope, botID: String(parts[1]))
    }

    var identifier: String { "\(scope.uuidString):\(botID)" }
}

struct ShortcutBotWorkspace {
    let url: String
    let scope: UUID
    let activeRevision: UUID?
}

struct ShortcutBotDestination: Identifiable {
    let id = UUID()
    let name: String
    let workspace: ShortcutBotWorkspace
    let botID: String
    let isGroup: Bool
}

enum ShortcutBotError: LocalizedError, Equatable {
    case emptyMessage
    case noPrimaryBot
    case noBots
    case botUnavailable
    case connectionChanged
    case dictationAlreadyOpen
    case dictationFailed(String)
    case voiceFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyMessage: "Enter or dictate a message to send."
        case .noPrimaryBot: "This Jaz workspace has no primary bot."
        case .noBots: "No Jaz bots are available."
        case .botUnavailable: "This bot is unavailable. Choose a bot in the shortcut again."
        case .connectionChanged: "The Jaz connection changed. Run the shortcut again."
        case .dictationAlreadyOpen: "Finish the current dictation or voice chat first."
        case let .dictationFailed(message): message
        case let .voiceFailed(message): message
        }
    }
}
