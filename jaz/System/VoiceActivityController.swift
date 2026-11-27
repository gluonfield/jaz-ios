import ActivityKit
import UIKit

@MainActor
final class VoiceActivityController {
    private let onCommand: (VoiceActivityCommand) -> Void
    private var activity: Activity<ConversationActivity>?
    private var lastUpdate: (state: ConversationActivity.ContentState, task: Task<Void, Never>)?
    private var becameReady = false
    var title = "Jaz"
    var kind = "chat"
    var installationID = ""

    init(onCommand: @escaping (VoiceActivityCommand) -> Void) {
        self.onCommand = onCommand
    }

    func update(sessionID: String, phase: LiveVoiceSession.Phase, muted: Bool, working: Bool) {
        let state: ConversationActivity.ContentState
        switch phase {
        case .connecting:
            state = .init(status: "connecting", detail: "Connecting voice")
        case .listening where muted:
            state = .init(status: "muted", detail: "Microphone muted")
        case .listening where working:
            state = .init(status: "working", detail: "Working")
        case .listening:
            state = .init(status: "listening", detail: "Listening")
        case .off, .error, .ending:
            end()
            return
        }
        if phase == .listening && !becameReady {
            becameReady = true
            if UIApplication.shared.applicationState == .active {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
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
            let attributes = ConversationActivity(conversationID: sessionID, title: title, kind: kind, mode: "voice", installationID: installationID)
            if let started = try? Activity.request(attributes: attributes, content: content, pushType: nil) {
                activity = started
                ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
            }
        }
    }

    func end() {
        becameReady = false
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
