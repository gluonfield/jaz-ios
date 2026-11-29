import ActivityKit
import OSLog
import UIKit

@MainActor
final class VoiceActivityController {
    private let onCommand: (VoiceActivityCommand) -> Void
    private let onDismissed: () -> Void
    private let logger = Logger(subsystem: "jazresearch.jaz", category: "VoiceActivity")
    private var activity: Activity<ConversationActivity>?
    private var lastUpdate: (state: ConversationActivity.ContentState, task: Task<Void, Never>)?
    private var stateWatcher: Task<Void, Never>?
    private var failurePresentation: Task<Void, Never>?
    /// When the call first listened; the activity counts up from here.
    private var listeningSince: Date?
    var title = "Jaz"
    var kind = "chat"
    var installationID = ""
    /// A bot's face; a chat has none.
    var avatars: [BotAvatar] = []

    init(onCommand: @escaping (VoiceActivityCommand) -> Void, onDismissed: @escaping () -> Void) {
        self.onCommand = onCommand
        self.onDismissed = onDismissed
    }

    func start(sessionID: String) throws {
        failurePresentation = nil
        let attributes = ConversationActivity(
            conversationID: sessionID, title: title, kind: kind,
            installationID: installationID, avatar: ActivityAvatar.save(avatars)
        )
        let state = ConversationActivity.ContentState(status: .connecting, detail: "Connecting")
        let started = try Activity.request(
            attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil
        )
        activity = started
        ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
        stateWatcher = Task { [weak self] in
            for await state in started.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended || state == .dismissed {
                    self?.onDismissed()
                    return
                }
            }
        }
    }

    func update(phase: LiveVoiceSession.Phase, muted: Bool, working: Bool) {
        var state: ConversationActivity.ContentState
        switch phase {
        case .connecting, .off, .error:
            return
        case .listening where muted:
            state = .init(status: .muted, detail: "Muted")
        case .listening where working:
            state = .init(status: .working, detail: "Working")
        case .listening:
            state = .init(status: .listening, detail: "Listening")
        case .ending:
            state = .init(status: .ending, detail: "Ending")
        }
        if phase == .listening && listeningSince == nil {
            listeningSince = .now
            if UIApplication.shared.applicationState == .active {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        state.startedAt = listeningSince
        guard let activity, (lastUpdate?.state ?? activity.content.state) != state else { return }
        let previous = lastUpdate?.task
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        lastUpdate = (state, task)
    }

    func fail(_ reason: String) {
        logger.error("Talk to Jaz failed")
        guard let (current, previous) = detachActivity() else { return }
        let message = String(decoding: reason.utf8.prefix(512), as: UTF8.self)
        let state = ConversationActivity.ContentState(status: .error, detail: message)
        let content = ActivityContent(state: state, staleDate: nil)
        let time = BackgroundTime(name: "Show Jaz voice error")
        failurePresentation = Task {
            await previous?.value
            await current.update(content, alertConfiguration: Self.failureAlert(message: message))
            // ActivityKit removes ended activities from the island immediately.
            Task {
                defer { time.end() }
                try? await Task.sleep(for: .seconds(5))
                await current.end(content, dismissalPolicy: .after(.now + 60))
            }
        }
    }

    static func failureAlert(
        message: String,
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AlertConfiguration? {
        guard SystemNotificationSound.isEnabled(in: environment) else { return nil }
        return AlertConfiguration(title: "Talk to Jaz", body: "\(message)", sound: .default)
    }

    func waitForFailurePresentation() async {
        await failurePresentation?.value
    }

    func end() {
        guard let (current, previous) = detachActivity() else { return }
        Task {
            await previous?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func detachActivity() -> (Activity<ConversationActivity>, Task<Void, Never>?)? {
        listeningSince = nil
        guard let current = activity else { return nil }
        activity = nil
        ControlJazVoiceIntent.setHandler(for: current.id, nil)
        stateWatcher?.cancel()
        stateWatcher = nil
        let previous = lastUpdate?.task
        previous?.cancel()
        lastUpdate = nil
        return (current, previous)
    }
}
