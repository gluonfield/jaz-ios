import SwiftUI

/// Desktop's bubble for a prompt sent into the running turn that its agent
/// has not taken yet, under the live status's turn.
struct PendingSteerBubble: View {
    var prompt: QueuedMessage

    private var attachmentCount: Int {
        prompt.attachmentIDs?.count ?? 0
    }

    var body: some View {
        MessageRow(edge: .trailing, widthLimit: MessageBubbleLook.prompt.widthLimit(in:)) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Steering...")
                    .font(JazFont.ui(11, weight: .medium))
                    .foregroundStyle(JazTheme.primary)
                    .padding(.bottom, 4)
                if !prompt.text.trimmed.isEmpty {
                    SelectableText(text: MentionText.attributed(prompt.text, fontSize: 16))
                        .environment(\.messageText, prompt.text)
                }
                if attachmentCount > 0 {
                    HStack(spacing: 6) {
                        // Desktop's 13 px glyph beside its 12 px count.
                        LucideGlyph(icon: .paperclip, size: 13 * JazFont.scale)
                            .foregroundStyle(JazTheme.primary)
                        Text("\(attachmentCount) attachment\(attachmentCount == 1 ? "" : "s")")
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.ink)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(JazTheme.bg))
                    .padding(.top, 8)
                }
            }
            .messageBubble(.prompt)
            .messageInteractions(
                MessageInteractionTarget(role: .user, text: prompt.text),
                quote: prompt.contexts?.lazy.compactMap(MessageReply.init(context:)).first,
                lift: .bubble(.prompt)
            )
        }
    }
}

extension AnyTransition {
    /// Desktop's steering bubble arriving: a fade with an 8 pt rise on a
    /// 380/30 spring. It leaves at once.
    static func pendingSteer(reduceMotion: Bool) -> AnyTransition {
        let arrival: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
        return .asymmetric(
            insertion: arrival.animation(.interpolatingSpring(stiffness: 380, damping: 30)),
            removal: .identity
        )
    }
}
