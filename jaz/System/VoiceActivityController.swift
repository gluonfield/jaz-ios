import ActivityKit
import UIKit

@MainActor
final class VoiceActivityController {
    private let onCommand: (VoiceActivityCommand) -> Void
    private var activity: Activity<ConversationActivity>?
    private var lastUpdate: (state: ConversationActivity.ContentState, task: Task<Void, Never>)?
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

    /// Starts the Live Activity upfront and throws the system's refusal when
    /// running outside Jaz (where iOS requires a Live Activity before opening
    /// the microphone).
    func start(sessionID: String) throws {
        guard activity == nil else { return }
        let attributes = ConversationActivity(
            conversationID: sessionID, title: title, kind: kind,
            installationID: installationID, avatar: ActivityAvatar.save(avatars)
        )
        let content = ActivityContent(
            state: ConversationActivity.ContentState(status: "connecting", detail: "Connecting"),
            staleDate: nil
        )
        let started = try Activity.request(attributes: attributes, content: content, pushType: nil)
        activity = started
        ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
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
        case .off, .error, .ending:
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
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = ConversationActivity(
                conversationID: sessionID, title: title, kind: kind,
                installationID: installationID, avatar: ActivityAvatar.save(avatars)
            )
            if let started = try? Activity.request(attributes: attributes, content: content, pushType: nil) {
                activity = started
                ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
            }
        }
    }

    func end() {
        listeningSince = nil
        guard let current = activity else {
            return
        }
        activity = nil
        ControlJazVoiceIntent.setHandler(for: current.id, nil)
        let previous = lastUpdate?.task
        previous?.cancel()
        lastUpdate = nil
        Task {
            await previous?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
