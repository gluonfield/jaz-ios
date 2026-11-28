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
                glyph: "mic.fill",
                url: DictationActivity.url
            )
        } status: { context in
            if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt)
            } else {
                Text("Starting")
            }
        } controls: { _ in
            Button(intent: ControlDictationIntent(.stop)) {
                ActivityRound(symbol: "xmark")
            }
            .accessibilityLabel("Stop and keep as a draft")
            Button(intent: ControlDictationIntent(.send)) {
                ActivityRound(symbol: "arrow.up", fill: .blue)
            }
            .accessibilityLabel("Send")
        } compact: { context in
            if let startedAt = context.state.startedAt {
                ActivityTimer(since: startedAt, alignment: .trailing)
            } else {
                ProgressView()
            }
        }
    }
}
