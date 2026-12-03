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
                glyph: context.state.status == .error ? "exclamationmark.triangle.fill" : "waveform",
                url: context.state.status.canEnd ? context.attributes.url : nil,
                isLoading: context.state.status.showsLoadingIndicator
            )
        } status: { context in
            if context.state.status == .listening, let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text(context.state.detail)
                    .lineLimit(context.state.status == .error ? 4 : 1)
            }
        } controls: { context in
            if context.state.status.canMute {
                let muted = context.state.status == .muted
                Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .toggleMute)) {
                    ActivityRound(
                        symbol: muted ? "mic.slash.fill" : "mic.fill",
                        fill: muted ? .white : .white.opacity(0.2),
                        ink: muted ? .black : .white
                    )
                }
                .accessibilityLabel(muted ? "Unmute" : "Mute")
            }
            if context.state.status.canEnd {
                Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .end)) {
                    ActivityRound(symbol: "xmark", fill: .red)
                }
                .accessibilityLabel("End Voice")
            }
        } compact: { context in
            if context.state.status == .error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityLabel(context.state.detail)
            } else if context.state.status.showsLoadingIndicator {
                ProgressView()
            } else if context.state.status == .muted {
                Image(systemName: "mic.slash.fill")
            } else if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt, alignment: .trailing)
            } else {
                ProgressView()
            }
        }
    }
}
