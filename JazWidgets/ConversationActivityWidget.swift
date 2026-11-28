import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A voice call with a bot or chat: the call's time or state over its name,
/// and Mute and End. Tapping it opens the call.
struct JazConversationActivity: Widget {
    var body: some WidgetConfiguration {
        sessionActivity(for: ConversationActivity.self) { context in
            ActivitySubject(
                name: context.attributes.title,
                avatar: context.attributes.avatar,
                glyph: "waveform",
                url: context.attributes.url
            )
        } status: { context in
            if context.state.status == "listening", let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text(context.state.detail)
            }
        } controls: { context in
            if context.state.status != "connecting" {
                let muted = context.state.status == "muted"
                Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .toggleMute)) {
                    ActivityRound(
                        symbol: muted ? "mic.slash.fill" : "mic.fill",
                        fill: muted ? .white : .white.opacity(0.2),
                        ink: muted ? .black : .white
                    )
                }
                .accessibilityLabel(muted ? "Unmute" : "Mute")
            }
            Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .end)) {
                ActivityRound(symbol: "xmark", fill: .red)
            }
            .accessibilityLabel("End Voice")
        } compact: { context in
            if context.state.status == "muted" {
                Image(systemName: "mic.slash.fill")
            } else if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt, alignment: .trailing)
            } else {
                ProgressView()
            }
        }
    }
}
