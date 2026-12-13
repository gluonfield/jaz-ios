import SwiftUI
import UIKit

/// How a reaction, the reply bar and a lifted message come and go: springs
/// that answer the finger at once and settle without a wobble. Reduce Motion
/// keeps a short fade and drops the travel. The setting is read here, so the
/// store that animates a reaction and the views that draw it agree.
enum MessageMotion {
    static var reduced: Bool { UIAccessibility.isReduceMotionEnabled }
    private static let fade = Animation.easeOut(duration: 0.15)

    /// A reaction landing on a message, changing, or leaving it.
    static var reaction: Animation {
        reduced ? fade : .spring(response: 0.3, dampingFraction: 0.7)
    }

    /// The reply bar opening above the composer, changing its quote, or closing.
    static var replyBar: Animation {
        reduced ? fade : .spring(response: 0.34, dampingFraction: 0.84)
    }

    /// How far a message sinks under a held finger before it lifts.
    static var pressedScale: CGFloat {
        reduced ? 1 : 0.97
    }

    /// A message sinking under a held finger. It waits out a tap or the
    /// start of a scroll, which leave the message still.
    static var press: Animation {
        .easeOut(duration: 0.24).delay(0.12)
    }

    /// A pressed message lifting off the page, its reactions and actions
    /// arriving beside it.
    static var lift: Animation {
        reduced ? fade : .spring(response: 0.32, dampingFraction: 0.78)
    }

    /// A lifted message settling back into its row.
    static var settle: Animation {
        reduced ? fade : .smooth(duration: 0.24)
    }
}

extension AnyTransition {
    /// A reaction growing out of the message's own edge.
    static func messageReaction(anchor: UnitPoint) -> AnyTransition {
        MessageMotion.reduced ? .opacity : .scale(scale: 0.3, anchor: anchor).combined(with: .opacity)
    }

    /// One quote taking another's place inside the reply bar.
    static var replyQuote: AnyTransition {
        .opacity.combined(with: .offset(y: MessageMotion.reduced ? 0 : 6))
    }

    /// The reply bar rising out of the composer and sinking back into it.
    static var replyBar: AnyTransition {
        MessageMotion.reduced
            ? .opacity
            : .opacity
                .combined(with: .offset(y: 10))
                .combined(with: .scale(scale: 0.96, anchor: .bottomLeading))
    }
}
