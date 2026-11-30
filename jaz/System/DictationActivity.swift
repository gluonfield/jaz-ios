import ActivityKit
import AppIntents
import Foundation

/// A dictation to one bot, shown while Jaz records outside the app.
nonisolated struct DictationActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When the microphone opened; nil while the recording prepares.
        var startedAt: Date?
        /// Why the recording could not start or continue; nil while active.
        var error: String? = nil
    }

    var botName: String
    /// The bot's face, as `ActivityAvatar` names it.
    var avatar: String?

    /// Opens the chat that is recording.
    static var url: URL? {
        URL(string: "jaz://dictation")
    }
}

nonisolated enum DictationCommand: String, AppEnum {
    case stop, send

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Dictation Control")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .stop: "Stop Dictation",
        .send: "Send Dictation"
    ]
}

struct ControlDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control Jaz Dictation"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    /// The app's recording; the widget extension only draws the buttons.
    @MainActor static var handler: ((DictationCommand) -> Void)?

    @Parameter(title: "Action")
    var command: DictationCommand

    init() {}

    init(_ command: DictationCommand) {
        self.command = command
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.handler?(command)
        return .result()
    }
}
