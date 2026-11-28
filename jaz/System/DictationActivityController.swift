import ActivityKit
import Foundation

/// Shows a dictation in the Dynamic Island and on the Lock Screen. The system
/// keeps a recording started outside Jaz only while this activity is up.
@MainActor
final class DictationActivityController {
    private var activity: Activity<DictationActivity>?
    private var update: Task<Void, Never>?

    init() {
        // A recording ends with the app, so whatever an earlier launch left is stale.
        for stale in Activity<DictationActivity>.activities {
            Task {
                await stale.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Throws the system's refusal: Live Activities turned off, or a start it does not allow.
    func start(botName: String, avatars: [BotAvatar]) throws {
        guard activity == nil else { return }
        let attributes = DictationActivity(botName: botName, avatar: ActivityAvatar.save(avatars))
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: nil), staleDate: nil)
        activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
    }

    func microphoneOpened(at date: Date) {
        guard let activity else { return }
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: date), staleDate: nil)
        update = Task {
            await activity.update(content)
        }
    }

    func end() {
        guard let current = activity else { return }
        activity = nil
        let pending = update
        update = nil
        Task {
            await pending?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
