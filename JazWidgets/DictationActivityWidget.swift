import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A dictation recording outside Jaz: the running time over the bot's name,
/// and Stop and Send. Tapping it opens the bot's chat.
struct JazDictationActivity: Widget {
    var body: some WidgetConfiguration {
        sessionActivity(for: DictationActivity.self) { context in
            ActivitySubject(
                name: context.attributes.botName,
                avatar: context.attributes.avatar,
                glyph: context.state.error != nil ? "exclamationmark.triangle.fill" : "mic.fill",
                url: context.state.error == nil ? DictationActivity.url : nil,
                isLoading: context.state.startedAt == nil && context.state.error == nil
            )
        } status: { context in
            if let error = context.state.error {
                Text(error)
                    .lineLimit(4)
            } else if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text("Starting")
            }
        } controls: { context in
            if context.state.error == nil {
                Button(intent: ControlDictationIntent(.stop)) {
                    ActivityRound(symbol: "xmark")
                }
                .accessibilityLabel("Stop and keep as a draft")
                Button(intent: ControlDictationIntent(.send)) {
                    ActivityRound(symbol: "arrow.up", fill: .blue)
                }
                .accessibilityLabel("Send")
            }
        } compact: { context in
            if let error = context.state.error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityLabel(error)
            } else if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt, alignment: .trailing)
            } else {
                ProgressView()
            }
        }
    }
}
