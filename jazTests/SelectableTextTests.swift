import UIKit
import XCTest
@testable import jaz

@MainActor
final class SelectableTextTests: XCTestCase {
    func testLinkKeepsItsIconButCopyingLeavesTheIconOut() throws {
        let styled = MarkdownInlineStyle.attributedString("Read [the docs](https://selectable-text-fixture.invalid/docs) now", fontSize: 16)
        var missingFavicons: [URL] = []

        let rendered = SelectableTextRendering.attributedString(
            styled,
            lineSpacing: 4,
            alignment: .leading,
            traits: UITraitCollection(userInterfaceStyle: .dark)
        ) { missingFavicons.append($0) }

        XCTAssertTrue(rendered.containsAttachments(in: NSRange(location: 0, length: rendered.length)))
        XCTAssertEqual(missingFavicons, [URL(string: "https://selectable-text-fixture.invalid/docs")])
        XCTAssertEqual(SelectableTextRendering.plainText(rendered), "Read the docs now")
        let label = (rendered.string as NSString).range(of: "the docs")
        var linkRange = NSRange()
        _ = rendered.attribute(.link, at: label.location, effectiveRange: &linkRange)
        XCTAssertEqual(linkRange, label, "Decorative attachments must stay outside the actionable link range")
        XCTAssertNil(rendered.attribute(.link, at: label.location - 2, effectiveRange: nil))
        XCTAssertNil(rendered.attribute(.link, at: label.location - 1, effectiveRange: nil))
        XCTAssertEqual(rendered.attribute(.link, at: label.location, effectiveRange: nil) as? URL, URL(string: "https://selectable-text-fixture.invalid/docs"))
        let font = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.pointSize, 16 * JazFont.scale, accuracy: 0.01)
    }

    /// A PDF link leads with a PDF badge and underlines its name, so it reads
    /// as something to open; copying keeps only the name.
    func testPDFLinkShowsABadgeAndAnUnderlinedName() throws {
        let styled = MarkdownInlineStyle.attributedString("Open [deck.pdf](/Users/me/deck.pdf) now", fontSize: 16)

        let rendered = SelectableTextRendering.attributedString(
            styled,
            lineSpacing: 4,
            alignment: .leading,
            traits: UITraitCollection(userInterfaceStyle: .dark)
        ) { XCTFail("A file asked for a favicon: \($0)") }

        let name = (rendered.string as NSString).range(of: "deck.pdf")
        let attachment = rendered.attribute(.attachment, at: name.location - 2, effectiveRange: nil) as? NSTextAttachment
        let badge = try XCTUnwrap(attachment?.image?.size)
        XCTAssertGreaterThan(badge.width, badge.height * 1.2, "The PDF link kept the plain document icon")
        XCTAssertEqual(rendered.attribute(.underlineStyle, at: name.location, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        let after = (rendered.string as NSString).range(of: " now")
        XCTAssertNil(rendered.attribute(.underlineStyle, at: after.location, effectiveRange: nil))
        XCTAssertNil(rendered.attribute(.underlineStyle, at: name.location - 2, effectiveRange: nil))
        XCTAssertEqual(SelectableTextRendering.plainText(rendered), "Open deck.pdf now")
    }

    /// A web link's favicon alone left its words looking like body text.
    /// Every link's label is underlined in a softer ink than its words, in
    /// both appearances; the icon, the words around it and a bot mention,
    /// which reads as a name, stay plain.
    func testEveryLinkLabelIsUnderlinedInSoftInk() throws {
        let source = "Read [the docs](https://example.com/docs), mail [us](mailto:hi@example.com) or ask [@Helper](bot:helper) now"
        let styled = MentionText.attributed(source, fontSize: 16)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let rendered = SelectableTextRendering.attributedString(
                styled,
                lineSpacing: 4,
                alignment: .leading,
                traits: traits
            ) { _ in }
            let text = rendered.string as NSString
            let underline = UIColor(JazTheme.ink3).resolvedColor(with: traits)

            for label in ["the docs", "us"] {
                let range = text.range(of: label)
                var underlined = NSRange()
                let lineStyle = rendered.attribute(.underlineStyle, at: range.location, effectiveRange: &underlined)
                XCTAssertEqual(lineStyle as? Int, NSUnderlineStyle.single.rawValue, label)
                XCTAssertEqual(NSIntersectionRange(underlined, range), range, label)
                XCTAssertEqual(rendered.attribute(.underlineColor, at: range.location, effectiveRange: nil) as? UIColor, underline, label)
                let ink = rendered.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor
                XCTAssertEqual(ink, UIColor(JazTheme.primary).resolvedColor(with: traits), label)
                XCTAssertNotEqual(ink, underline, label)
            }

            let docs = text.range(of: "the docs")
            XCTAssertNil(rendered.attribute(.underlineStyle, at: docs.location - 1, effectiveRange: nil), "The gap took the underline")
            XCTAssertNil(rendered.attribute(.underlineStyle, at: docs.location - 2, effectiveRange: nil), "The favicon took the underline")
            for plain in ["Read", ", mail", "@Helper", " now"] {
                let range = text.range(of: plain)
                XCTAssertNotEqual(range.location, NSNotFound, plain)
                XCTAssertNil(rendered.attribute(.underlineStyle, at: range.location, effectiveRange: nil), plain)
            }
        }
    }
}
