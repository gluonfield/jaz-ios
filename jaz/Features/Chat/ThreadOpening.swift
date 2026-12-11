import SwiftUI

/// What a thread shows while its transcript is prepared: the outline of a
/// conversation, settled above the composer where the transcript lands. It
/// waits a moment before showing, so a thread that opens quickly never
/// flashes it.
struct ThreadOpeningPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: TranscriptRhythm.turnGap) {
            Spacer(minLength: 0)
            exchange(questionWidth: 210, answerInsets: [0, 28, 140])
            exchange(questionWidth: 150, answerInsets: [0, 92])
        }
        .transcriptColumn()
        .opacity(dimmed ? 0.6 : 1)
        .opacity(shown ? 1 : 0)
        .task {
            do {
                try await Task.sleep(for: .milliseconds(180))
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.3)) {
                shown = true
            }
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                dimmed = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening thread")
    }

    private func exchange(questionWidth: CGFloat, answerInsets: [CGFloat]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                Spacer(minLength: userMessageLeadingGutter)
                RoundedRectangle(cornerRadius: JazTheme.radiusBubble, style: .continuous)
                    .frame(maxWidth: questionWidth)
                    .frame(height: 40)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(answerInsets.enumerated()), id: \.offset) { _, inset in
                    Capsule()
                        .frame(height: 10)
                        .padding(.trailing, inset)
                }
            }
        }
        .foregroundStyle(JazTheme.surface3)
    }
}

extension AnyTransition {
    /// A thread's transcript arriving once it is ready: it fades in over the
    /// fading outline while its scroll container settles it above the
    /// composer. It leaves at once, so switching threads never shows two
    /// transcripts.
    static var threadTranscript: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.35)),
            removal: .identity
        )
    }

    /// The opening outline handing over to the transcript. It shows on its
    /// own schedule, so only its exit is a transition.
    static var threadOpeningPlaceholder: AnyTransition {
        .asymmetric(
            insertion: .identity,
            removal: .opacity.animation(.easeOut(duration: 0.2))
        )
    }
}
