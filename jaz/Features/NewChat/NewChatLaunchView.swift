import SwiftUI

/// A first message on its way into a thread that is still being created.
struct SentFirstMessage: Equatable {
    var message: ChatMessage
    var agent: String

    init(_ submission: NewChatSubmission, at sentAt: Date) {
        let turn = LiveTurn(
            sessionID: NewChatLaunchView.placeholderSessionID,
            user: submission.initialMessage?.trimmed ?? "",
            attachments: submission.attachments.map {
                LiveAttachment(id: $0.id, name: $0.name, size: $0.size, uploading: true)
            },
            at: sentAt
        )
        message = LiveTurnReconciler.syntheticUserMessage(turn, sequence: 1)
        agent = submission.agent
    }
}

/// A just-sent first message in the thread's own frame, column and composer,
/// so the thread can replace New Chat without anything moving.
struct NewChatLaunchView: View {
    /// The thread the preview stands in for; its images are cached under it.
    static let placeholderSessionID = "new-chat-launch"

    var sent: SentFirstMessage

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The message arrives once this view is in place, so it rises in on its
    /// own rather than fading in with the whole view.
    @State private var messageShown = false

    var body: some View {
        ThreadScaffold {
            ScrollView {
                VStack(alignment: .leading, spacing: TranscriptRhythm.turnGap) {
                    if messageShown {
                        MessageBubble(message: sent.message, sessionID: Self.placeholderSessionID)
                            .transition(.sentMessage(reduceMotion: reduceMotion))
                        SessionLivenessIndicator(
                            agent: sent.agent,
                            starting: true,
                            updatedAtDate: .now,
                            lastActivityDate: .now
                        )
                        .padding(.top, TranscriptRhythm.statusLineInset)
                        .transition(.statusLine(reduceMotion: reduceMotion))
                    }
                }
                .transcriptColumn()
                .onAppear {
                    messageShown = true
                }
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollDisabled(true)
        } dock: {
            ChatComposer(
                sessionID: Self.placeholderSessionID,
                running: true,
                onSend: { _, _, _ in },
                onVoice: {},
                onCancel: {}
            )
            .allowsHitTesting(false)
        }
    }
}
