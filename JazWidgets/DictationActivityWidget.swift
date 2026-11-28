import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A dictation recording outside Jaz: the bot's face, the running time over
/// its name, and Stop and Send. Tapping it opens the bot's chat.
struct JazDictationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            HStack(spacing: 12) {
                face(context, size: ActivityMetrics.row)
                lines(context)
                controls
            }
            .activityCard()
            .widgetURL(DictationActivity.url)
        } dynamicIsland: { context in
            DynamicIsland {
                activityIsland(
                    face: face(context, size: ActivityMetrics.row),
                    lines: lines(context),
                    trailing: controls
                )
            } compactLeading: {
                face(context, size: ActivityMetrics.compactFace)
            } compactTrailing: {
                if let startedAt = context.state.startedAt {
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
            .widgetURL(DictationActivity.url)
        }
    }

    private func lines(_ context: ActivityViewContext<DictationActivity>) -> some View {
        ActivityLines(name: context.attributes.botName) {
            if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text("Starting")
            }
        }
    }

    private func face(_ context: ActivityViewContext<DictationActivity>, size: CGFloat) -> some View {
        ActivityFace(avatar: context.attributes.avatar, glyph: "mic.fill", size: size)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button(intent: ControlDictationIntent(.stop)) {
                ActivityRound(symbol: "xmark")
            }
            .accessibilityLabel("Stop and keep as a draft")
            Button(intent: ControlDictationIntent(.send)) {
                ActivityRound(symbol: "arrow.up", fill: .blue)
            }
            .accessibilityLabel("Send")
        }
        .buttonStyle(.plain)
    }
}
