import UIKit
import XCTest
@testable import jaz

@MainActor
final class SelectableTextTests: XCTestCase {
    func testLinkKeepsItsIconButCopyingLeavesTheIconOut() throws {
        let styled = MarkdownInlineStyle.attributedString("Read [the docs](https://example.com/docs) now", fontSize: 16)
        var missingFavicons: [URL] = []

        let rendered = SelectableTextRendering.attributedString(
            styled,
            lineSpacing: 4,
            alignment: .leading,
            traits: UITraitCollection(userInterfaceStyle: .dark)
        ) { missingFavicons.append($0) }

        XCTAssertTrue(rendered.containsAttachments(in: NSRange(location: 0, length: rendered.length)))
        XCTAssertEqual(missingFavicons, [URL(string: "https://example.com/docs")])
        XCTAssertEqual(SelectableTextRendering.plainText(rendered), "Read the docs now")
        let label = (rendered.string as NSString).range(of: "the docs")
        var linkRange = NSRange()
        _ = rendered.attribute(.link, at: label.location, effectiveRange: &linkRange)
        XCTAssertEqual(linkRange, label, "Decorative attachments must stay outside the actionable link range")
        XCTAssertNil(rendered.attribute(.link, at: label.location - 2, effectiveRange: nil))
        XCTAssertNil(rendered.attribute(.link, at: label.location - 1, effectiveRange: nil))
        XCTAssertEqual(rendered.attribute(.link, at: label.location, effectiveRange: nil) as? URL, URL(string: "https://example.com/docs"))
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
}
