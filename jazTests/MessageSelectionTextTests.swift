import UIKit
import XCTest
@testable import jaz

final class MessageSelectionTextTests: XCTestCase {
    func testSelectableTextIsDrawnWithoutMarkdownSyntax() throws {
        let markdown = "**Archive.** Run `git status` and read [the record](https://example.com/docs).\nNext line"
        let body = UIFont.systemFont(ofSize: 17)

        let rendered = MessageSelectionText.attributed(markdown, font: body, color: .label)

        XCTAssertEqual(rendered.string, "Archive. Run git status and read the record.\nNext line")
        let bold = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.traitBold))
        let codeStart = (rendered.string as NSString).range(of: "git status").location
        let code = try XCTUnwrap(rendered.attribute(.font, at: codeStart, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(code.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let linkStart = (rendered.string as NSString).range(of: "the record").location
        XCTAssertEqual(rendered.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://example.com/docs"))
    }
}
