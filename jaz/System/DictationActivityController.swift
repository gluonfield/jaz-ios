import ActivityKit
import Foundation

/// Shows a dictation in the Dynamic Island and on the Lock Screen. The system
/// keeps a recording started outside Jaz only while this activity is up.
@MainActor
final class DictationActivityController {
    private let onDismissed: () -> Void
    private var activity: Activity<DictationActivity>?
    private var update: Task<Void, Never>?
    private var stateWatcher: Task<Void, Never>?
    private var failurePresentation: Task<Void, Never>?

    init(onDismissed: @escaping () -> Void = {}) {
        self.onDismissed = onDismissed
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
        failurePresentation = nil
        let attributes = DictationActivity(botName: botName, avatar: ActivityAvatar.save(avatars))
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: nil), staleDate: nil)
        let started = try Activity.request(attributes: attributes, content: content, pushType: nil)
        activity = started
        stateWatcher = Task { [weak self] in
            for await state in started.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended || state == .dismissed {
                    self?.handleExternalDismissal(activityID: started.id)
                    return
                }
            }
        }
    }

    func microphoneOpened(at date: Date) {
        guard let activity else { return }
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: date), staleDate: nil)
        let previous = update
        update = Task {
            await previous?.value
            await activity.update(content)
        }
    }

    func fail(_ reason: String) {
        guard let (current, pending) = detachActivity() else { return }
        let message = String(decoding: reason.utf8.prefix(512), as: UTF8.self)
        let content = ActivityContent(state: DictationActivity.ContentState(startedAt: nil, error: message), staleDate: nil)
        let alert = Self.failureAlert(message: message)
        let holdDuration: Duration = SystemNotificationDelivery.current == .standard ? .seconds(5) : .zero
        let time = BackgroundTime(name: "Show Jaz dictation error")
        failurePresentation = Task {
            await pending?.value
            await current.update(content, alertConfiguration: alert)
            if holdDuration == .zero {
                await current.end(content, dismissalPolicy: .immediate)
                time.end()
            } else {
                // ActivityKit removes ended activities from the island immediately.
                Task {
                    defer { time.end() }
                    try? await Task.sleep(for: holdDuration)
                    await current.end(content, dismissalPolicy: .after(.now + 60))
                }
            }
        }
    }

    static func failureAlert(
        message: String,
        delivery: SystemNotificationDelivery = .current
    ) -> AlertConfiguration? {
        guard delivery == .standard else { return nil }
        return AlertConfiguration(title: "Start Dictation", body: "\(message)", sound: .default)
    }

    func waitForFailurePresentation() async {
        await failurePresentation?.value
    }

    func end() {
        guard let (current, pending) = detachActivity() else { return }
        Task {
            await pending?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func handleExternalDismissal(activityID: String) {
        guard activity?.id == activityID else { return }
        _ = detachActivity()
        onDismissed()
    }

    private func detachActivity() -> (Activity<DictationActivity>, Task<Void, Never>?)? {
        guard let current = activity else { return nil }
        activity = nil
        stateWatcher?.cancel()
        stateWatcher = nil
        let pending = update
        update = nil
        return (current, pending)
    }
}
