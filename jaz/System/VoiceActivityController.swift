import ActivityKit
import UIKit

@MainActor
final class VoiceActivityController {
    private var activity: Activity<ConversationActivity>?
    private var becameReady = false
    var title = "Jaz"
    var kind = "chat"
    var installationID = ""

    func update(
        sessionID: String, phase: LiveVoiceSession.Phase, muted: Bool, working: Bool,
        onCommand: @escaping (VoiceActivityCommand) -> Void
    ) {
        if phase == .off || phase == .error || phase == .ending {
            end()
            return
        }
        if phase == .listening && !becameReady {
            becameReady = true
            if UIApplication.shared.applicationState == .active {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        let status = phase == .connecting ? "connecting" : muted ? "muted" : working ? "working" : "listening"
        let detail = phase == .connecting ? "Connecting voice" : muted ? "Microphone muted" : working ? "Working" : "Listening"
        let content = ActivityContent(
            state: ConversationActivity.ContentState(status: status, detail: detail),
            staleDate: nil
        )
        if let activity {
            guard activity.content.state != content.state else {
                return
            }
            Task {
                await activity.update(content)
            }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = ConversationActivity(conversationID: sessionID, title: title, kind: kind, mode: "voice", installationID: installationID)
            if let started = try? Activity.request(attributes: attributes, content: content, pushType: nil) {
                activity = started
                ControlJazVoiceIntent.handlers[started.id] = onCommand
            }
        }
    }

    func end() {
        becameReady = false
        guard let current = activity else {
            return
        }
        activity = nil
        ControlJazVoiceIntent.handlers.removeValue(forKey: current.id)
        Task {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
