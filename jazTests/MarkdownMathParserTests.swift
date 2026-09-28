import XCTest
@testable import jaz

final class MarkdownMathParserTests: XCTestCase {
    func testParsesBracketedDisplayMathAcrossLines() {
        let result = MarkdownMathParser.parseBlock(
            lines: ["Before", "\\[", "E = mc^2", "\\]", "After"],
            index: 1
        )

        XCTAssertEqual(
            result,
            MarkdownMathBlockParse(expression: "E = mc^2", nextIndex: 4)
        )
    }

    func testParsesDollarDisplayMathOnOneLine() {
        let result = MarkdownMathParser.parseBlock(lines: ["$$x^2 + y^2$$"], index: 0)

        XCTAssertEqual(
            result,
            MarkdownMathBlockParse(expression: "x^2 + y^2", nextIndex: 1)
        )
    }

    func testInlineMathIgnoresCodeAndFindsProseDelimiters() {
        let segments = InlineMathSegmenter.parse("`\\(code\\)` and \\(x + y\\)")

        XCTAssertEqual(
            segments,
            [
                InlineMathSegment(text: "`\\(code\\)` and ", isMath: false),
                InlineMathSegment(text: "x + y", isMath: true),
            ]
        )
    }
}
