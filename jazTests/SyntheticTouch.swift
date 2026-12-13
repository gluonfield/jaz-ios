import Darwin
import UIKit

/// A finger on a hosted window, delivered through `UIApplication.sendEvent`
/// as the system's touch stream is, so hit testing, gesture recognizers,
/// menus and lists see a real press. Test-only: it reaches UIKit's touch
/// setters and IOKit's digitizer events by name.
@MainActor
struct SyntheticFinger {
    private let window: UIWindow
    private let touch: UITouch

    /// Puts a finger down at a point of the window.
    init?(downAt point: CGPoint, in window: UIWindow) {
        guard let event = TouchEvents.current, let view = window.hitTest(point, with: nil) else { return nil }
        self.window = window
        touch = UITouch()
        touch.setValue(window, forSelector: "setWindow:")
        touch.setValue(view, forSelector: "setView:")
        touch.setInt(1, forSelector: "setTapCount:")
        touch.setPoint(point, resetting: true)
        touch.setBool(true, forSelector: "_setIsFirstTouchForView:")
        touch.setInt(1, forSelector: "_setPathIndex:")
        touch.setInt(2, forSelector: "_setPathIdentity:")
        send(.began, at: point, through: event)
    }

    /// Slides the finger to another point of the window.
    func move(to point: CGPoint) {
        guard let event = TouchEvents.current else { return }
        send(.moved, at: point, through: event)
    }

    /// Drag from the current position over successive frames, keeping the finger down.
    func drag(by translation: CGVector, steps: Int) async throws {
        let start = touch.location(in: window)
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            move(to: CGPoint(x: start.x + translation.dx * fraction, y: start.y + translation.dy * fraction))
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Lifts the finger where it is.
    func lift() {
        guard let event = TouchEvents.current else { return }
        send(.ended, at: touch.location(in: window), through: event)
    }

    /// A press held long enough to open a context menu or lift a message, then lifted.
    static func hold(_ point: CGPoint, in window: UIWindow, for duration: Duration = .milliseconds(900)) async -> Bool {
        await tap(point, in: window, holding: duration)
    }

    /// A tap: down, a short hold, up.
    static func tap(_ point: CGPoint, in window: UIWindow, holding: Duration = .milliseconds(90)) async -> Bool {
        guard let finger = SyntheticFinger(downAt: point, in: window) else { return false }
        try? await Task.sleep(for: holding)
        finger.lift()
        return true
    }

    private func send(_ phase: UITouch.Phase, at point: CGPoint, through event: UIEvent) {
        touch.setInt(phase.rawValue, forSelector: "setPhase:")
        touch.setPoint(point, resetting: phase == .began)
        touch.setDouble(ProcessInfo.processInfo.systemUptime, forSelector: "setTimestamp:")
        let hid = TouchEvents.digitizerEvent(at: point, touching: phase != .ended, moved: phase == .moved)
        touch.setPointer(hid, forSelector: "_setHidEvent:")
        event.perform(NSSelectorFromString("_clearTouches"))
        event.setPointer(hid, forSelector: "_setHIDEvent:")
        event.addTouch(touch)
        if phase == .began {
            offerToHostedRecognizers(at: point, through: event)
        }
        UIApplication.shared.sendEvent(event)
        if let hid {
            Unmanaged<AnyObject>.fromOpaque(hid).release()
        }
    }

    /// SwiftUI keeps the UIKit recognisers its views bring in containers
    /// beside its hosting view, where a real touch finds them by hit
    /// testing. The finger is offered to the container under it.
    private func offerToHostedRecognizers(at point: CGPoint, through event: UIEvent) {
        let hitTest = NSSelectorFromString("_hitTestWithContext:")
        let offer = NSSelectorFromString("_addGestureRecognizersFromContainer:toTouch:")
        guard event.responds(to: offer), let touched = touch.view else { return }
        for view in sequence(first: touched, next: \.superview) {
            guard view.responds(to: hitTest),
                  let context = TouchEvents.hitTestContext(at: view.convert(point, from: window), for: event),
                  let found = view.perform(hitTest, with: context)?.takeUnretainedValue(),
                  !(found is UIView) else { continue }
            _ = event.perform(offer, with: found, with: touch)
            return
        }
    }
}

private enum TouchEvents {
    @MainActor static var current: UIEvent? {
        UIApplication.shared.perform(NSSelectorFromString("_touchesEvent"))?.takeUnretainedValue() as? UIEvent
    }

    /// What UIKit hit tests a point of a view with.
    @MainActor static func hitTestContext(at point: CGPoint, for event: UIEvent) -> AnyObject? {
        let selector = NSSelectorFromString("contextWithPoint:radius:event:")
        guard let type = NSClassFromString("_UIHitTestContext"), let method = class_getClassMethod(type, selector) else {
            return nil
        }
        typealias Make = @convention(c) (AnyClass, Selector, CGPoint, CGFloat, UIEvent) -> AnyObject?
        return unsafeBitCast(method_getImplementation(method), to: Make.self)(type, selector, point, 0, event)
    }

    private typealias CreateHand = @convention(c) (
        CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32,
        Double, Double, Double, Double, Double, DarwinBoolean, DarwinBoolean, UInt32
    ) -> UnsafeMutableRawPointer?
    private typealias CreateFinger = @convention(c) (
        CFAllocator?, UInt64, UInt32, UInt32, UInt32,
        Double, Double, Double, Double, Double, DarwinBoolean, DarwinBoolean, UInt32
    ) -> UnsafeMutableRawPointer?
    private typealias Append = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
    private typealias SetInteger = @convention(c) (UnsafeMutableRawPointer, UInt32, Int, UInt32) -> Void

    private static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T {
        unsafeBitCast(dlsym(iokit, name), to: type)
    }

    /// A hand holding one finger, as the digitizer reports it.
    static func digitizerEvent(at point: CGPoint, touching: Bool, moved: Bool) -> UnsafeMutableRawPointer? {
        let time = mach_absolute_time()
        let range: UInt32 = 1 << 0
        let touch: UInt32 = 1 << 1
        let position: UInt32 = 1 << 2
        let hand = symbol("IOHIDEventCreateDigitizerEvent", as: CreateHand.self)(
            kCFAllocatorDefault, time, 3, 0, 0, touch, 0, 0, 0, 0, 0, 0, false, false, 0
        )
        guard let hand else { return nil }
        let setInteger = symbol("IOHIDEventSetIntegerValueWithOptions", as: SetInteger.self)
        let digitizerBase: UInt32 = 11 << 16
        setInteger(hand, digitizerBase + 25, 1, 0xF000_0000)
        setInteger(hand, 4, 1, 0xF000_0000)
        let mask = moved ? position : (range | touch)
        let finger = symbol("IOHIDEventCreateDigitizerFingerEvent", as: CreateFinger.self)(
            kCFAllocatorDefault, time, 1, 2, mask, Double(point.x), Double(point.y), 0, 0, 0,
            DarwinBoolean(touching), DarwinBoolean(touching), 0
        )
        if let finger {
            symbol("IOHIDEventAppendEvent", as: Append.self)(hand, finger, 0)
            Unmanaged<AnyObject>.fromOpaque(finger).release()
        }
        return hand
    }
}

private extension NSObject {
    func setValue(_ value: AnyObject, forSelector name: String) {
        guard responds(to: NSSelectorFromString(name)) else { return }
        _ = perform(NSSelectorFromString(name), with: value)
    }

    func setInt(_ value: Int, forSelector name: String) {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, value)
    }

    func setBool(_ value: Bool, forSelector name: String) {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, value)
    }

    func setDouble(_ value: Double, forSelector name: String) {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Double) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, value)
    }

    func setPointer(_ value: UnsafeMutableRawPointer?, forSelector name: String) {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, value)
    }
}

private extension UITouch {
    func setPoint(_ point: CGPoint, resetting: Bool) {
        let selector = NSSelectorFromString("_setLocationInWindow:resetPrevious:")
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, point, resetting)
    }
}

private extension UIEvent {
    func addTouch(_ touch: UITouch) {
        let selector = NSSelectorFromString("_addTouch:forDelayedDelivery:")
        guard responds(to: selector) else { return }
        typealias Adder = @convention(c) (AnyObject, Selector, UITouch, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Adder.self)(self, selector, touch, false)
    }
}
