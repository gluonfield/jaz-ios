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
    /// The finger stayed. The message's frame on screen comes with it.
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

    /// The transcript watches for held messages once it shows one. A
    /// message shown outside a scroll view is watched for by its window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let ground = enclosingScrollView ?? window else { return }
        if ground.gestureRecognizers?.contains(where: { $0 is MessageHoldRecognizer }) != true {
            ground.addGestureRecognizer(MessageHoldRecognizer())
        }
    }
}

/// One finger resting on a message long enough to lift it. Until then it
/// stays out of the way: a finger that moves on scrolls the transcript, and
/// one that leaves taps what it was on.
private final class MessageHoldRecognizer: UIGestureRecognizer {
    /// How long the finger rests before the message lifts.
    private static let rest: TimeInterval = 0.4
    /// How far a resting finger may drift.
    private static let drift: CGFloat = 10

    private weak var area: MessageHoldView?
    private var start = CGPoint.zero
    private var timer: Timer?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard area == nil, numberOfTouches == 1, let touch = touches.first, let view,
              let area = Self.area(at: touch.location(in: view), of: view, under: view) else {
            // A second finger, or a finger on nothing that lifts.
            finish(.cancelled)
            return
        }
        self.area = area
        start = touch.location(in: view)
        area.press(true)
        let timer = Timer(timeInterval: Self.rest, target: self, selector: #selector(lift), userInfo: nil, repeats: false)
        // The transcript may be tracking a scroll that never began.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible, let touch = touches.first, let view else { return }
        let point = touch.location(in: view)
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
        timer?.invalidate()
        timer = nil
        area?.press(false)
        area = nil
    }

    @objc private func lift() {
        guard state == .possible, let area else { return }
        area.press(false)
        area.hold(area.convert(area.bounds, to: nil))
        // Recognised, the hold ends the touch for everything else under it.
        state = .began
    }

    /// The liftable message a point of the transcript lies on.
    private static func area(at point: CGPoint, of transcript: UIView, under view: UIView) -> MessageHoldView? {
        if let area = view as? MessageHoldView {
            return area.bounds.contains(area.convert(point, from: transcript)) ? area : nil
        }
        for child in view.subviews {
            if let found = area(at: point, of: transcript, under: child) {
                return found
            }
        }
        return nil
    }
}
