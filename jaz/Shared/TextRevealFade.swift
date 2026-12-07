import SwiftUI
import UIKit

/// How text that arrives while a reply streams comes in: word by word, or a
/// table cell as one piece so its row arrives whole.
enum StreamReveal {
    case words
    case whole
}

extension EnvironmentValues {
    /// Set under a reply that is streaming; text drawn anywhere else, and
    /// text already there when the reply appeared, is drawn at once.
    @Entry var streamReveal: StreamReveal?
}

/// Fades text into a text view as desktop's word fade does: each piece a beat
/// after the one before, never waiting long. Only the drawn opacity changes,
/// through TextKit rendering attributes, so the text, its layout and the
/// reader's selection stay as they are and a piece that has been shown is
/// never faded again.
final class TextRevealFade {
    static let duration: CFTimeInterval = 0.7
    static let stagger: CFTimeInterval = 0.024
    static let longestWait: CFTimeInterval = 0.8
    private static let word = try? NSRegularExpression(pattern: #"\S+\s*"#)

    private struct Piece {
        var range: NSRange
        var start: CFTimeInterval
    }

    private var pieces: [Piece] = []
    private var lastStart: CFTimeInterval = 0
    private var link: CADisplayLink?
    private weak var view: UITextView?

    func reveal(_ range: NSRange, as reveal: StreamReveal, in view: UITextView, now: CFTimeInterval = CACurrentMediaTime()) {
        self.view = view
        let ranges = switch reveal {
        case .words: Self.word?.matches(in: view.attributedText.string, range: range).map(\.range) ?? [range]
        case .whole: [range]
        }
        for range in ranges {
            lastStart = min(max(now, lastStart + Self.stagger), now + Self.longestWait)
            pieces.append(Piece(range: range, start: lastStart))
        }
        draw(at: now)
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func stop() {
        pieces = []
        draw(at: 0)
    }

    @objc private func tick(_ link: CADisplayLink) {
        draw(at: link.targetTimestamp)
    }

    /// Draws every piece as far in as it is at `now`. A piece that has
    /// finished goes back to the colours its text carries.
    func draw(at now: CFTimeInterval) {
        guard let view, let layout = view.textLayoutManager else {
            pieces = []
            return finish()
        }
        layout.removeRenderingAttribute(.foregroundColor, for: layout.documentRange)
        pieces.removeAll { now >= $0.start + Self.duration }
        for piece in pieces {
            let shown = Self.eased(max(0, now - piece.start) / Self.duration)
            view.textStorage.enumerateAttribute(.foregroundColor, in: piece.range) { color, range, _ in
                guard let color = color as? UIColor, let textRange = layout.textRange(for: range) else { return }
                layout.addRenderingAttribute(.foregroundColor, value: color.withAlphaComponent(color.cgColor.alpha * shown), for: textRange)
            }
        }
        view.subviews.forEach { $0.redrawText() }
        if pieces.isEmpty { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
    }

    /// Desktop's `cubic-bezier(.37, .55, .86, .88)`.
    static func eased(_ progress: Double) -> Double {
        func curve(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var t = progress
        for _ in 0..<6 {
            let slope = 3 * (1 - t) * (1 - t) * 0.37 + 6 * (1 - t) * t * (0.86 - 0.37) + 3 * t * t * (1 - 0.86)
            t -= (curve(t, 0.37, 0.86) - progress) / slope
        }
        return curve(t, 0.55, 0.88)
    }
}

private extension UIView {
    /// Rendering attributes change what a text view draws next, not what it
    /// has drawn, so the views holding its lines are asked to draw again. The
    /// text view itself is left alone: asking it lays the transcript out
    /// again on every frame.
    func redrawText() {
        setNeedsDisplay()
        subviews.forEach { $0.redrawText() }
    }
}

private extension NSTextLayoutManager {
    func textRange(for range: NSRange) -> NSTextRange? {
        guard let start = location(documentRange.location, offsetBy: range.location),
              let end = location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }
}
