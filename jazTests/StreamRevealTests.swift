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

        fade.draw(at: 100 + TextRevealFade.stagger + TextRevealFade.duration)
        XCTAssertTrue(fading(in: view).isEmpty)
    }

    func testABurstNeverWaitsLongAndACellFadesAsOnePiece() throws {
        let words = Array(repeating: "word", count: 100).joined(separator: " ")
        let view = try textView(words)
        let all = NSRange(location: 0, length: view.textStorage.length)

        let burst = TextRevealFade()
        burst.reveal(all, as: .words, in: view, now: 100)
        burst.draw(at: 100 + TextRevealFade.longestWait + TextRevealFade.duration)
        XCTAssertTrue(fading(in: view).isEmpty)

        let cell = TextRevealFade()
        cell.reveal(all, as: .whole, in: view, now: 100)
        cell.draw(at: 100.1)
        XCTAssertEqual(fading(in: view).map(\.range), [all])
    }

    /// The fade changes what the text view draws, not only what it records.
    func testAFadingWordIsDrawnFaint() throws {
        let view = try textView("Word")
        let fade = TextRevealFade()
        let full = ink(in: view)
        XCTAssertGreaterThan(full, 0)

        fade.reveal(NSRange(location: 0, length: 4), as: .whole, in: view, now: 100)
        fade.draw(at: 100.05)
        XCTAssertLessThan(ink(in: view), full * 0.8)

        fade.draw(at: 101)
        XCTAssertEqual(ink(in: view), full, accuracy: full * 0.02)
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
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        let view = UITextView(usingTextLayoutManager: true)
        view.frame = window.bounds
        view.backgroundColor = .clear
        view.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black])
        window.addSubview(view)
        window.isHidden = false
        view.layoutIfNeeded()
        self.window = window
        return view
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
