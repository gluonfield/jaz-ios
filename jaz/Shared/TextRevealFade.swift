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

    /// Set once a transcript is on screen: a reply that appears in it from
    /// then on arrived while the reader watched, so even its first words
    /// fade in.
    @Entry var showsArrivals = false
}

extension View {
    /// Marks what appears inside this view, after the view itself has, as
    /// having arrived while the reader watched.
    func marksArrivals() -> some View {
        modifier(ArrivalsMarker())
    }
}

private struct ArrivalsMarker: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .environment(\.showsArrivals, shown)
            .onAppear { shown = true }
            .onDisappear { shown = false }
    }
}

/// When each piece of arriving text starts to fade in. A reply arrives in
/// batches a fraction of a second apart; shown as they land, each batch would
/// appear at once and the reply would stutter. The pieces waiting to start
/// are instead spread over the time the next batch is expected in, so words
/// follow one another at an even pace whether a batch holds three or
/// thirty, and none waits longer than that for its turn.
struct StreamRevealPacing {
    /// Words of a slow reply still follow one another this closely.
    static let longestBeat: CFTimeInterval = 0.045
    /// How far apart batches are taken to be until two have been seen: the
    /// transcript's refresh interval.
    static let usualGap: CFTimeInterval = 0.16
    /// A pause in the reply is not its pace; neither is a double delivery.
    static let gapLimits: ClosedRange<CFTimeInterval> = 0.08...0.32
    /// How far each batch moves the pace towards its own gap.
    private static let follow = 0.4

    private var gap = usualGap
    private var lastArrival: CFTimeInterval?

    /// The time between the starts of the `waiting` pieces, those that just
    /// arrived at `now` included.
    mutating func beat(for waiting: Int, at now: CFTimeInterval) -> CFTimeInterval {
        if let lastArrival {
            let seen = min(max(now - lastArrival, Self.gapLimits.lowerBound), Self.gapLimits.upperBound)
            gap += (seen - gap) * Self.follow
        }
        lastArrival = now
        return min(Self.longestBeat, gap / Double(max(1, waiting)))
    }
}

/// Fades text into a text view as it streams: each word rises from clear to
/// its own colour, a beat after the one before. Only the drawn opacity
/// changes, through TextKit rendering attributes, so the text, its layout and
/// the reader's selection stay as they are and a piece that has been shown is
/// never faded again.
final class TextRevealFade {
    /// Long enough to read as a fade, short enough that the end of a reply
    /// is settled before the reader reaches it.
    static let duration: CFTimeInterval = 0.4
    private static let word = try? NSRegularExpression(pattern: #"\S+\s*"#)

    private struct Piece {
        var range: NSRange
        var start: CFTimeInterval
    }

    private static let pieceLimit = 48
    private static let revealUTF16Limit = 1_024
    private var pieces: [Piece] = []
    private var painted: NSRange?
    private var pacing = StreamRevealPacing()
    private var link: CADisplayLink?
    private weak var view: UITextView?

    var isActive: Bool { !pieces.isEmpty }

    func reveal(_ range: NSRange, as reveal: StreamReveal, in view: UITextView, now: CFTimeInterval = CACurrentMediaTime()) {
        self.view = view
        guard range.length <= Self.revealUTF16Limit else { return }
        let ranges = switch reveal {
        case .words: Self.word?.matches(in: view.attributedText.string, range: range).map(\.range) ?? [range]
        case .whole: [range]
        }
        guard !ranges.isEmpty else { return }
        if pieces.count + ranges.count > Self.pieceLimit {
            clearPaint()
            pieces.removeAll()
        }
        guard ranges.count <= Self.pieceLimit else { return }
        // Pieces still waiting are in text order at the end; they and the
        // new ones share the pace, the first starting now.
        let waiting = pieces.firstIndex { $0.start > now } ?? pieces.count
        pieces += ranges.map { Piece(range: $0, start: now) }
        let beat = pacing.beat(for: pieces.count - waiting, at: now)
        for index in waiting..<pieces.count {
            pieces[index].start = now + beat * Double(index - waiting)
        }
        draw(at: now)
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// The text view's text was set again, unchanged up to `length`. That
    /// drops what was drawn: pieces before `length` carry on fading and the
    /// rest shows as it now reads.
    func carryOn(through length: Int, now: CFTimeInterval = CACurrentMediaTime()) {
        painted = nil
        guard !pieces.isEmpty else { return }
        pieces.removeAll { NSMaxRange($0.range) > length }
        draw(at: now)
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
        clearPaint()
        pieces.removeAll { now >= $0.start + Self.duration }
        for piece in pieces {
            painted = painted.map { NSUnionRange($0, piece.range) } ?? piece.range
            let shown = Self.eased(max(0, now - piece.start) / Self.duration)
            view.textStorage.enumerateAttribute(.foregroundColor, in: piece.range) { color, range, _ in
                guard let color = color as? UIColor, let textRange = layout.textRange(for: range) else { return }
                layout.addRenderingAttribute(.foregroundColor, value: color.withAlphaComponent(color.cgColor.alpha * shown), for: textRange)
            }
        }
        view.subviews.forEach { $0.redrawText() }
        if pieces.isEmpty { finish() }
    }

    private func clearPaint() {
        defer { painted = nil }
        guard let painted, let layout = view?.textLayoutManager,
              let range = layout.textRange(for: painted) else { return }
        layout.removeRenderingAttribute(.foregroundColor, for: range)
    }

    func stop() {
        clearPaint()
        pieces.removeAll()
        finish()
    }

    private func finish() {
        link?.invalidate()
        link = nil
    }

    /// Ease-out: a word is legible almost as soon as it starts and settles
    /// softly, so the reply reads as flowing in rather than as a grey tail
    /// trailing behind it.
    static func eased(_ progress: Double) -> Double {
        let left = 1 - min(1, max(0, progress))
        return 1 - left * left * left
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
