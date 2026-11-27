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
        if let avatars = DictationActivity.avatars {
            try? FileManager.default.removeItem(at: avatars)
        }
    }

    var isEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func start(botName: String, avatar: Data?) {
        guard activity == nil, isEnabled else { return }
        let attributes = DictationActivity(botName: botName, avatar: avatar.flatMap(Self.save))
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: nil), staleDate: nil)
        activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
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
            if let avatar = current.attributes.avatar, let avatars = DictationActivity.avatars {
                try? FileManager.default.removeItem(at: avatars.appending(path: avatar))
            }
        }
    }

    private static func save(_ avatar: Data) -> String? {
        guard let avatars = DictationActivity.avatars else { return nil }
        let name = "\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: avatars, withIntermediateDirectories: true)
            try avatar.write(to: avatars.appending(path: name))
            return name
        } catch {
            return nil
        }
    }
}
