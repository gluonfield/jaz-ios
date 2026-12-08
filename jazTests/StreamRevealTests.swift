import UIKit
import XCTest
@testable import jaz

/// A reply still arriving: its unfinished end is held or closed, and what it
/// adds fades into the text view once.
@MainActor
final class StreamRevealTests: XCTestCase {
    private let reply = """
    ## Choosing a process

    For a bracket at **20,000 parts a year**, stamping wins. Allow `6 to 8 weeks` and read [the guide](https://example.com/guide) first.

    - **Stamping** suits flat parts
    - [ ] Order samples

    ```js
    const cost = tooling / volume | 0
    ```

    | Process | Tooling | Best for |
    | --- | :---: | --- |
    | Stamping | High | Flat parts in volume |
    | Laser | None | **Short** runs |

    Start with laser-cut prototypes.

    """

    func testAReplyArrivingLetterByLetterNeverShowsRawMarkdownOrARaggedRow() {
        for end in reply.indices {
            let shown = MarkdownStreamingTail.shown(String(reply[..<end]))
            for block in MarkdownBlockParser.parse(shown) {
                switch block.kind {
                case let .table(header, _, rows):
                    XCTAssertEqual(header.count, 3, shown)
                    XCTAssertTrue(rows.allSatisfy { $0.count == 3 && $0.allSatisfy { !$0.isEmpty } }, shown)
                    assertNoRawMarkdown(header + rows.flatMap { $0 }, in: shown)
                case let .prose(text), let .heading(_, text), let .quote(text):
                    assertNoRawMarkdown([text], in: shown)
                case let .list(list):
                    assertNoRawMarkdown(list.items.map(\.text), in: shown)
                case .code, .math, .rule, .image, .footnotes:
                    break
                }
            }
        }
        XCTAssertEqual(MarkdownStreamingTail.shown(reply), reply)
    }

    func testATableWaitsForEachRowToBeWhole() {
        let header = "Intro\n\n| A | B |"
        XCTAssertEqual(MarkdownStreamingTail.shown(header), "Intro\n\n")
        XCTAssertEqual(MarkdownStreamingTail.shown(header + "\n| --- | -"), "Intro\n\n")
        let table = header + "\n| --- | --- |"
        XCTAssertEqual(MarkdownStreamingTail.shown(table), table)
        XCTAssertEqual(MarkdownStreamingTail.shown(table + "\n| one | tw"), table + "\n")
        XCTAssertEqual(MarkdownStreamingTail.shown(table + "\n| one | two |"), table + "\n| one | two |")
        XCTAssertEqual(MarkdownStreamingTail.shown("```\n| A | B"), "```\n| A | B", "Code arrives as written")
    }

    func testNewWordsFadeInABeatApartAndShownWordsAreLeftAlone() throws {
        let view = try textView("Settled words then three more")
        let fade = TextRevealFade()
        let added = (view.attributedText.string as NSString).range(of: "three more")

        fade.reveal(added, as: .words, in: view, now: 100)
        fade.draw(at: 100 + TextRevealFade.duration / 2)
        let midway = fading(in: view)
        XCTAssertEqual(midway.map(\.range), [NSRange(location: added.location, length: 6), NSRange(location: added.location + 6, length: 4)])
        XCTAssertGreaterThan(midway[0].alpha, midway[1].alpha, "The second word starts a beat after the first")
        XCTAssertLessThan(midway[0].alpha, 1)

        fade.draw(at: 100 + StreamRevealPacing.longestBeat + TextRevealFade.duration)
        XCTAssertTrue(fading(in: view).isEmpty)
    }

    func testABurstNeverWaitsLongAndACellFadesAsOnePiece() throws {
        let words = Array(repeating: "word", count: 100).joined(separator: " ")
        let view = try textView(words)
        let all = NSRange(location: 0, length: view.textStorage.length)

        let burst = TextRevealFade()
        burst.reveal(all, as: .words, in: view, now: 100)
        burst.draw(at: 100 + StreamRevealPacing.usualGap + TextRevealFade.duration)
        XCTAssertTrue(fading(in: view).isEmpty)

        let cell = TextRevealFade()
        cell.reveal(all, as: .whole, in: view, now: 100)
        cell.draw(at: 100.1)
        XCTAssertEqual(fading(in: view).map(\.range), [all])
    }

    /// A batch is spread over the time the next one is expected in: a few
    /// words follow one another at an unhurried beat, many at a quick one,
    /// and the pace follows how often batches really arrive.
    func testABatchIsSpreadOverTheTimeUntilTheNextIsExpected() {
        var pacing = StreamRevealPacing()
        XCTAssertEqual(pacing.beat(for: 1, at: 10), StreamRevealPacing.longestBeat)
        XCTAssertEqual(pacing.beat(for: 2, at: 10.16), StreamRevealPacing.longestBeat)
        XCTAssertEqual(pacing.beat(for: 40, at: 10.32) * 40, StreamRevealPacing.usualGap, accuracy: 0.001)

        var quick = StreamRevealPacing()
        var slow = StreamRevealPacing()
        for batch in 0..<12 {
            _ = quick.beat(for: 40, at: Double(batch) * 0.08)
            _ = slow.beat(for: 40, at: Double(batch) * 0.3)
        }
        XCTAssertEqual(quick.beat(for: 40, at: 12 * 0.08) * 40, 0.08, accuracy: 0.005)
        XCTAssertEqual(slow.beat(for: 40, at: 12 * 0.3) * 40, 0.3, accuracy: 0.005)

        var paused = StreamRevealPacing()
        _ = paused.beat(for: 40, at: 0)
        XCTAssertLessThanOrEqual(paused.beat(for: 40, at: 30) * 40, StreamRevealPacing.gapLimits.upperBound, "A pause is not the reply's pace")
    }

    /// Words still waiting when the next batch lands share its pace: every
    /// word starts in reading order, none in a clump at the end.
    func testWordsWaitingWhenABatchArrivesArePacedWithIt() throws {
        let words = Array(repeating: "word", count: 60).joined(separator: " ")
        let view = try textView(words)
        let length = view.textStorage.length
        let fade = TextRevealFade()

        fade.reveal(NSRange(location: 0, length: length / 2), as: .words, in: view, now: 100)
        fade.reveal(NSRange(location: length / 2, length: length - length / 2), as: .words, in: view, now: 100.08)
        fade.draw(at: 100.25)
        let alphas = fading(in: view).map(\.alpha)
        XCTAssertGreaterThan(Set(alphas).count, 20, "Words started together: \(alphas)")
        XCTAssertTrue(zip(alphas, alphas.dropFirst()).allSatisfy { $0 >= $1 }, "A later word is ahead of an earlier one: \(alphas)")
        XCTAssertGreaterThan(try XCTUnwrap(alphas.last), 0, "The last word was still waiting long after it arrived")
    }

    /// A word shows at once and settles softly, with no jump at either end.
    func testAWordEasesOutFromClearToItsOwnColour() {
        XCTAssertEqual(TextRevealFade.eased(0), 0)
        XCTAssertEqual(TextRevealFade.eased(1), 1)
        XCTAssertGreaterThan(TextRevealFade.eased(0.25), 0.5)
        let steps = stride(from: 0.0, through: 1.0, by: 0.02).map(TextRevealFade.eased)
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.07 })
    }

    /// The fade changes what the text view draws, not only what it records.
    func testAFadingWordIsDrawnFaint() throws {
        let view = try textView("Word")
        let fade = TextRevealFade()
        let full = ink(in: view)
        XCTAssertGreaterThan(full, 0)

        fade.reveal(NSRange(location: 0, length: 4), as: .whole, in: view, now: 100)
        fade.draw(at: 100.01)
        XCTAssertLessThan(ink(in: view), full * 0.8)

        fade.draw(at: 101)
        XCTAssertEqual(ink(in: view), full, accuracy: full * 0.02)
    }

    /// The change that ends a reply brings its last words. They fade in as
    /// the rest did, the words before them carry on fading, and text set
    /// after that is drawn at once.
    func testTheLastWordsOfAReplyFadeInAndNothingSnaps() throws {
        let view = try transcriptTextView()
        let coordinator = SelectableText.Coordinator()

        coordinator.render(content("Scrap held"), revealing: .words, in: view)
        XCTAssertEqual(fadingEnd(in: view), 10)
        coordinator.render(content("Scrap held steady."), revealing: nil, in: view)
        XCTAssertEqual(fadingEnd(in: view), 18, "The reply's last word was drawn at once")
        XCTAssertEqual(fading(in: view).first?.range.location, 0, "Words still fading snapped to full")

        coordinator.render(content("Scrap held steady. Later edit"), revealing: nil, in: view)
        XCTAssertEqual(fadingEnd(in: view), 18)
    }

    /// Closing a link or a marker rewrites the end of the text. The words
    /// before the change carry on fading; the rewritten end is not faded
    /// a second time.
    func testWordsBeforeARewrittenEndCarryOnFading() throws {
        let view = try transcriptTextView()
        let coordinator = SelectableText.Coordinator()

        coordinator.render(content("Alpha beta gamma"), revealing: .words, in: view)
        XCTAssertEqual(fadingEnd(in: view), 16)
        coordinator.render(content("Alpha beta delta"), revealing: .words, in: view)
        XCTAssertEqual(fading(in: view).first?.range.location, 0)
        XCTAssertEqual(fadingEnd(in: view), 11, "Only the words before the change are still fading")
    }

    private func assertNoRawMarkdown(_ texts: [String], in shown: String, line: UInt = #line) {
        for text in texts {
            let drawn = String(MarkdownInlineStyle.attributedString(text, fontSize: 16).characters)
            XCTAssertNil(drawn.rangeOfCharacter(from: CharacterSet(charactersIn: "|*`[]#")), "\(drawn) from \(shown)", line: line)
        }
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private func textView(_ text: String) throws -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black])
        try show(view)
        return view
    }

    /// The transcript's own text view, empty, as `SelectableText` makes it.
    private func transcriptTextView() throws -> TranscriptTextView {
        let view = TranscriptTextView(usingTextLayoutManager: true)
        try show(view)
        return view
    }

    private func show(_ view: UITextView) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        view.frame = window.bounds
        view.backgroundColor = .clear
        window.addSubview(view)
        window.isHidden = false
        view.layoutIfNeeded()
        self.window = window
    }

    private func content(_ text: String) -> SelectableText.Coordinator.Content {
        SelectableText.Coordinator.Content(text: AttributedString(text), lineSpacing: 4, alignment: .leading, colorScheme: .light)
    }

    /// Where the text still fading in ends.
    private func fadingEnd(in view: UITextView) -> Int {
        fading(in: view).map { NSMaxRange($0.range) }.max() ?? 0
    }

    /// How much the text view has drawn, as the sum of its pixels' opacity.
    private func ink(in view: UITextView) -> Double {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let pixels = image.cgImage?.dataProvider?.data as Data? else { return 0 }
        return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Double(pixels[$1]) }
    }
}

/// The pieces of a text view that are fading in, in order.
@MainActor
func fading(in view: UITextView) -> [(range: NSRange, alpha: CGFloat)] {
    guard let layout = view.textLayoutManager else { return [] }
    var pieces: [(range: NSRange, alpha: CGFloat)] = []
    layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { layout, attributes, range in
        if let color = attributes[.foregroundColor] as? UIColor {
            let start = layout.offset(from: layout.documentRange.location, to: range.location)
            let length = layout.offset(from: range.location, to: range.endLocation)
            pieces.append((NSRange(location: start, length: length), color.cgColor.alpha))
        }
        return true
    }
    return pieces
}
