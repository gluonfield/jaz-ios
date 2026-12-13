import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Where a message that can be lifted lies in the transcript, for the
/// transcript's hold recogniser to find under a finger. A SwiftUI gesture on
/// the message would wrap the text views that draw it, and a touch that
/// starts in one of those then never reaches the scroll view around them.
struct MessageHoldArea: UIViewRepresentable {
    /// A finger came down on the message, or left it before it lifted.
    var press: (Bool) -> Void
    /// The finger stayed. The message's frame in its window comes with it,
    /// which is where SwiftUI's global space puts it too.
    var hold: (CGRect) -> Void

    func makeUIView(context: Context) -> MessageHoldView {
        let view = MessageHoldView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: MessageHoldView, context: Context) {
        view.press = press
        view.hold = hold
    }
}

final class MessageHoldView: UIView {
    fileprivate var press: (Bool) -> Void = { _ in }
    fileprivate var hold: (CGRect) -> Void = { _ in }

    /// The transcript watches for held messages once it shows one.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let transcript = enclosingScrollView else { return }
        if transcript.gestureRecognizers?.contains(where: { $0 is MessageHoldRecognizer }) != true {
            transcript.addGestureRecognizer(MessageHoldRecognizer())
        }
    }
}

/// One finger resting on a message long enough to lift it. Until then it
/// stays out of the way: a finger that moves on scrolls the transcript, and
/// one that leaves taps what it was on. A stock long press cannot tell the
/// message a finger has come down on it.
private final class MessageHoldRecognizer: UIGestureRecognizer {
    /// How long the finger rests before the message lifts.
    private static let rest: TimeInterval = 0.4
    /// How far a resting finger may drift.
    private static let drift: CGFloat = 10

    private weak var area: MessageHoldView?
    /// Where the finger came down in the window: a transcript that scrolls
    /// under a resting finger has not moved it.
    private var start = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard numberOfTouches == 1, let touch = touches.first, let view,
              let area = Self.area(at: touch.location(in: nil), under: view) else {
            // A second finger, or a finger on nothing that lifts.
            finish(.cancelled)
            return
        }
        self.area = area
        start = touch.location(in: nil)
        area.press(true)
        // The transcript may be tracking a scroll that never began.
        perform(#selector(lift), with: nil, afterDelay: Self.rest, inModes: [.common])
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible, let point = touches.first?.location(in: nil) else { return }
        if hypot(point.x - start.x, point.y - start.y) > Self.drift {
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(.ended)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(.cancelled)
    }

    /// The finger left: a hold that lifted its message is over, and one that
    /// had not yet never was.
    private func finish(_ end: UIGestureRecognizer.State) {
        if state == .possible {
            state = .failed
        } else if state == .began {
            state = end
        }
    }

    override func reset() {
        super.reset()
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        release()
    }

    @objc private func lift() {
        guard state == .possible, let area else { return }
        release()
        area.hold(area.convert(area.bounds, to: nil))
        // Recognised, the hold ends the touch for everything else under it.
        state = .began
    }

    /// The message is no longer pressed.
    private func release() {
        area?.press(false)
        area = nil
    }

    /// The liftable message under a point of the window.
    private static func area(at point: CGPoint, under view: UIView) -> MessageHoldView? {
        if let area = view as? MessageHoldView {
            return area.bounds.contains(area.convert(point, from: nil)) ? area : nil
        }
        return view.subviews.lazy.compactMap { area(at: point, under: $0) }.first
    }
}
