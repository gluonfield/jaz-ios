import ActivityKit
import OSLog
import UIKit

@MainActor
final class VoiceActivityController {
    private let onCommand: (VoiceActivityCommand) -> Void
    private let logger = Logger(subsystem: "jazresearch.jaz", category: "VoiceActivity")
    private var activity: Activity<ConversationActivity>?
    private var lastUpdate: (state: ConversationActivity.ContentState, task: Task<Void, Never>)?
    private var stateWatcher: Task<Void, Never>?
    /// When the call first listened; the activity counts up from here.
    private var listeningSince: Date?
    var title = "Jaz"
    var kind = "chat"
    var installationID = ""
    /// A bot's face; a chat has none.
    var avatars: [BotAvatar] = []

    init(onCommand: @escaping (VoiceActivityCommand) -> Void) {
        self.onCommand = onCommand
    }

    func start(sessionID: String) throws {
        let state = ConversationActivity.ContentState(status: "connecting", detail: "Connecting")
        try requestActivity(sessionID: sessionID, content: ActivityContent(state: state, staleDate: nil))
    }

    func update(sessionID: String, phase: LiveVoiceSession.Phase, muted: Bool, working: Bool) {
        var state: ConversationActivity.ContentState
        switch phase {
        case .connecting:
            state = .init(status: "connecting", detail: "Connecting")
        case .listening where muted:
            state = .init(status: "muted", detail: "Muted")
        case .listening where working:
            state = .init(status: "working", detail: "Working")
        case .listening:
            state = .init(status: "listening", detail: "Listening")
        case .ending:
            state = .init(status: "ending", detail: "Ending")
        case .off, .error:
            end()
            return
        }
        if phase == .listening && listeningSince == nil {
            listeningSince = .now
            if UIApplication.shared.applicationState == .active {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        state.startedAt = listeningSince
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            // Compare the last requested state while ActivityKit catches up.
            guard (lastUpdate?.state ?? activity.content.state) != state else { return }
            let previous = lastUpdate?.task
            previous?.cancel()
            let task = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                await activity.update(content)
            }
            lastUpdate = (state, task)
        } else if phase == .connecting, ActivityAuthorizationInfo().areActivitiesEnabled {
            try? requestActivity(sessionID: sessionID, content: content)
        }
    }

    private func requestActivity(
        sessionID: String,
        content: ActivityContent<ConversationActivity.ContentState>
    ) throws {
        let attributes = ConversationActivity(
            conversationID: sessionID, title: title, kind: kind,
            installationID: installationID, avatar: ActivityAvatar.save(avatars)
        )
        let started = try Activity.request(attributes: attributes, content: content, pushType: nil)
        activity = started
        ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
        stateWatcher = Task { [weak self] in
            for await state in started.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended || state == .dismissed {
                    self?.onCommand(.end)
                    return
                }
            }
        }
    }

    func fail(_ reason: String) -> Task<Void, Never>? {
        logger.error("Talk to Jaz failed: \(reason, privacy: .private)")
        guard let (current, previous) = detachActivity() else { return nil }
        let message = String(reason.prefix(240))
        let state = ConversationActivity.ContentState(status: "error", detail: message)
        let content = ActivityContent(state: state, staleDate: nil)
        let time = BackgroundTime(name: "Show Jaz voice error")
        return Task {
            defer { time.end() }
            await previous?.value
            await current.update(content, alertConfiguration: AlertConfiguration(
                title: "Talk to Jaz", body: "\(message)", sound: .default
            ))
            // ActivityKit removes ended activities from the island immediately.
            try? await Task.sleep(for: .seconds(5))
            await current.end(content, dismissalPolicy: .after(.now + 60))
        }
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
