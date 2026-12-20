import UIKit

extension UIWindow {
    /// Presses the control a person reaches by its label, as VoiceOver does.
    /// SwiftUI describes its controls a moment after something starts
    /// reading them, so the press waits for the control to be there.
    func activate(_ label: String, within timeout: Duration = .seconds(5)) async -> Bool {
        guard AccessibilityAutomation.turnOn() else { return false }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !activateNow(label) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// The topmost page is searched first, so a sheet's control wins over
    /// one of the same name beneath it. VoiceOver offers the buttons inside
    /// a list's row as that row's actions.
    private func activateNow(_ label: String) -> Bool {
        firstElement { element in
            if element.accessibilityLabel == label,
               element.accessibilityActivate() || (element as? UIView)?.press() == true { return true }
            guard let action = element.accessibilityCustomActions?.first(where: { $0.name == label }) else { return false }
            return action.actionHandler?(action) == true
        }
    }

    func containsAccessibilityElement(_ label: String) -> Bool {
        matchesElement(label) { _ in true }
    }

    /// Where the control a person reaches by its label is, for a finger to
    /// press it there.
    func accessibilityFrame(of label: String, within timeout: Duration = .seconds(5)) async -> CGRect? {
        guard AccessibilityAutomation.turnOn() else { return nil }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var frame: CGRect?
        while !matchesElement(label, matching: { element in
            frame = element.accessibilityFrame
            return true
        }) {
            guard ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return frame
    }

    private func matchesElement(_ label: String, matching predicate: (NSObject) -> Bool) -> Bool {
        firstElement { $0.accessibilityLabel == label && predicate($0) }
    }

    private func firstElement(where predicate: (NSObject) -> Bool) -> Bool {
        var pending: [NSObject] = [self]
        var visited = 0
        while let next = pending.popLast(), visited < 50_000 {
            visited += 1
            if predicate(next) { return true }
            if let elements = next.accessibilityElements {
                pending += elements.compactMap { $0 as? NSObject }
            } else if !(next is UIView), next.accessibilityElementCount() != NSNotFound {
                pending += (0..<next.accessibilityElementCount()).compactMap { next.accessibilityElement(at: $0) as? NSObject }
            }
            if let view = next as? UIView {
                pending += view.subviews
            }
        }
        return false
    }
}

private extension UIView {
    /// A UIKit control leaves its activation to the touch VoiceOver makes
    /// for it, so a labelled bar button is pressed as that touch would.
    func press() -> Bool {
        guard let control = sequence(first: self, next: \.superview).lazy.compactMap({ $0 as? UIControl }).first else { return false }
        control.sendActions(for: .touchUpInside)
        return true
    }
}

/// SwiftUI describes its controls only while something reads them, as
/// VoiceOver or a UI test does. A hosted test says so itself for as long as
/// it runs, and leaves the simulator as it found it.
@MainActor
enum AccessibilityAutomation {
    private typealias Read = @convention(c) () -> Int32
    private typealias Write = @convention(c) (Int32) -> Void

    private static let library = dlopen(
        (ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? "") + "/usr/lib/libAccessibility.dylib",
        RTLD_NOW
    )
    private static var before: Int32?

    static func turnOn() -> Bool {
        guard let read = dlsym(library, "_AXSAutomationEnabled"), let write = dlsym(library, "_AXSSetAutomationEnabled") else {
            return false
        }
        if before == nil {
            before = unsafeBitCast(read, to: Read.self)()
        }
        unsafeBitCast(write, to: Write.self)(1)
        return true
    }

    static func restore() {
        guard let before, let write = dlsym(library, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(write, to: Write.self)(before)
        self.before = nil
    }
}
