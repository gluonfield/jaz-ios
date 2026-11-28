import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A voice call with a bot or chat: its face, the call's time or state over
/// its name, and Mute and End. Tapping it opens the call.
struct JazConversationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ConversationActivity.self) { context in
            HStack(spacing: 12) {
                face(context, size: ActivityMetrics.row)
                lines(context)
                controls(context)
            }
            .activityCard()
            .widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            DynamicIsland {
                activityIsland(
                    face: face(context, size: ActivityMetrics.row),
                    lines: lines(context),
                    trailing: controls(context)
                )
            } compactLeading: {
                face(context, size: ActivityMetrics.compactFace)
            } compactTrailing: {
                if context.state.status == "muted" {
                    Image(systemName: "mic.slash.fill")
                        .font(.body.weight(.semibold))
                } else if let startedAt = context.state.startedAt {
                    ActivityTimer(since: startedAt, alignment: .trailing)
                        .font(.body.weight(.semibold))
                } else {
                    ProgressView()
                        .tint(.white)
                }
            } minimal: {
                face(context, size: ActivityMetrics.compactFace)
            }
            .keylineTint(.white)
            .widgetURL(context.attributes.url)
        }
    }

    private func lines(_ context: ActivityViewContext<ConversationActivity>) -> some View {
        ActivityLines(name: context.attributes.title) {
            if context.state.status == "listening", let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text(context.state.detail)
            }
        }
    }

    private func face(_ context: ActivityViewContext<ConversationActivity>, size: CGFloat) -> some View {
        ActivityFace(avatar: context.attributes.avatar, glyph: "waveform", size: size)
    }

    private func controls(_ context: ActivityViewContext<ConversationActivity>) -> some View {
        HStack(spacing: 10) {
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
        }
        .buttonStyle(.plain)
    }
}
