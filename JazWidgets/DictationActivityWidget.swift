import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// A dictation recording outside Jaz: the bot's face on the left and the
/// running time on the right. Tapping it opens the bot's chat.
struct JazDictationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    face(context, size: 36)
                    Text(context.attributes.botName)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    time(context)
                        .font(.title3.weight(.semibold))
                }
                controls
            }
            .padding(16)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
            .widgetURL(DictationActivity.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    face(context, size: 36)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.botName)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    time(context)
                        .font(.title3.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    controls
                }
            } compactLeading: {
                face(context, size: 22)
            } compactTrailing: {
                time(context)
                    .font(.body.weight(.semibold))
            } minimal: {
                face(context, size: 22)
            }
            .keylineTint(.white)
            .widgetURL(DictationActivity.url)
        }
    }

    @ViewBuilder
    private func face(_ context: ActivityViewContext<DictationActivity>, size: CGFloat) -> some View {
        if let avatar = context.attributes.avatar,
           let file = DictationActivity.avatars?.appending(path: avatar),
           let image = UIImage(contentsOfFile: file.path) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "mic.fill")
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func time(_ context: ActivityViewContext<DictationActivity>) -> some View {
        if let startedAt = context.state.startedAt {
            // A timer takes all the width it is offered; hold it to its digits.
            Text("00:00")
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                        .multilineTextAlignment(.trailing)
                }
                .monospacedDigit()
        } else {
            ProgressView()
                .tint(.white)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button(intent: ControlDictationIntent(.stop)) {
                Label("Stop", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(.white.opacity(0.25))
            Button(intent: ControlDictationIntent(.send)) {
                Label("Send", systemImage: "arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .tint(.white)
            .foregroundStyle(.black)
        }
        .fontWeight(.semibold)
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
}
