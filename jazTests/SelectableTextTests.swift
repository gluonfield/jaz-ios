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
        XCTAssertEqual(rendered.attribute(.link, at: label.location, effectiveRange: nil) as? URL, URL(string: "https://example.com/docs"))
        let font = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.pointSize, 16 * JazFont.scale, accuracy: 0.01)
    }
}
