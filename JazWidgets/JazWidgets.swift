import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct JazWidgets: WidgetBundle {
    var body: some Widget {
        JazConversationActivity()
        JazDictationActivity()
        TalkToJazControl()
    }
}

struct TalkToJazControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "jaz.talk") {
            ControlWidgetButton(action: TalkToJazIntent()) {
                Label("Talk to Jaz", systemImage: "waveform")
            }
        }
        .displayName("Talk to Jaz")
        .description("Talk to your primary bot, or open its chat.")
    }
}

struct JazConversationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ConversationActivity.self) { context in
            HStack(spacing: 12) {
                Image(systemName: symbol(context))
                    .font(.system(size: 22, weight: .medium))
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.attributes.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(context.state.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if showsProgress(context) {
                    ProgressView()
                        .tint(.primary)
                }
            }
            .padding(16)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
            .widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: symbol(context))
                        .font(.title2)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.title)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Text(context.state.detail)
                            .font(.subheadline)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if context.attributes.mode == "voice" {
                            voiceControls(context)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: symbol(context))
            } compactTrailing: {
                if showsProgress(context) {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: context.state.status == "waiting" ? "questionmark" : symbol(context))
                }
            } minimal: {
                Image(systemName: symbol(context))
            }
            .keylineTint(.white)
            .widgetURL(context.attributes.url)
        }
    }

    private func showsProgress(_ context: ActivityViewContext<ConversationActivity>) -> Bool {
        context.state.status == "working" || context.state.status == "connecting"
    }

    private func voiceControls(_ context: ActivityViewContext<ConversationActivity>) -> some View {
        HStack(spacing: 8) {
            if context.state.status != "connecting" {
                let muted = context.state.status == "muted"
                Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .toggleMute)) {
                    Label(muted ? "Unmute" : "Mute", systemImage: muted ? "mic.slash" : "mic")
                        .labelStyle(.iconOnly)
                }
            }
            Button(intent: ControlJazVoiceIntent(activityID: context.activityID, command: .end)) {
                Label("End Voice", systemImage: "phone.down.fill")
                    .labelStyle(.iconOnly)
            }
            .tint(.red)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
    }

    private func symbol(_ context: ActivityViewContext<ConversationActivity>) -> String {
        return switch context.state.status {
        case "listening": "waveform"
        case "muted": "mic.slash"
        case "waiting": "questionmark.bubble"
        case "finished": "checkmark"
        case "error": "exclamationmark.bubble"
        default: context.attributes.mode == "voice" ? "waveform" : "bubble.left"
        }
    }
}
