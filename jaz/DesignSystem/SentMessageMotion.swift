import SwiftUI

/// A sent message's entrance, with the keyboard's exit that comes with it.
/// Whatever replaces the sent message waits for both to finish.
enum SentMessageMotion {
    static let rise: CGFloat = 56
    static let initialScale: CGFloat = 0.86
    static let animation = Animation.spring(response: 0.32, dampingFraction: 0.86)
    private static let settle: TimeInterval = 0.45

    /// What is left of the entrance of a message sent at `start`; never more
    /// than the whole entrance, whatever the clock does.
    static func remaining(since start: Date) -> Duration {
        let remaining = min(settle, max(0, settle - Date.now.timeIntervalSince(start)))
        return .milliseconds(Int(remaining * 1_000))
    }
}

extension AnyTransition {
    /// A sent message rising out of the composer into its place, as a
    /// messaging app sends one. It leaves without animating, so it never
    /// lingers beside the copy that replaces it.
    static func sentMessage(reduceMotion: Bool) -> AnyTransition {
        let arrival: AnyTransition = reduceMotion
            ? .opacity
            : .opacity
                .combined(with: .offset(y: SentMessageMotion.rise))
                .combined(with: .scale(scale: SentMessageMotion.initialScale, anchor: .bottomTrailing))
        return .asymmetric(
            insertion: arrival.animation(SentMessageMotion.animation),
            removal: .identity
        )
    }

    /// Desktop's live status line coming and going: a fade with a 4 pt rise
    /// from 98% scale, on a 0.3 s spring. Reduce Motion keeps only the fade.
    static func liveStatus(reduceMotion: Bool) -> AnyTransition {
        let motion: AnyTransition = reduceMotion
            ? .opacity
            : .opacity
                .combined(with: .offset(y: 4))
                .combined(with: .scale(scale: 0.98))
        return motion.animation(.spring(duration: 0.3, bounce: 0))
    }

    /// The live status line settling in just after a sent message lands. It
    /// leaves at once, so it never lingers over what replaces it.
    static func statusLine(reduceMotion: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.25).delay(reduceMotion ? 0 : 0.15)),
            removal: .identity
        )
    }
}
