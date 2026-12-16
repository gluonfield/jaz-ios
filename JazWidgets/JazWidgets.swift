import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct JazWidgets: WidgetBundle {
    var body: some Widget {
        JazArtifactWidget()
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
        .description("Talk to your primary bot without opening Jaz.")
    }
}
