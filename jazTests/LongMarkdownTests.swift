import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class LongMarkdownTests: XCTestCase {
    func testStreamingBufferKeepsAnOversizedFenceIntactAcrossSplitCRLF() {
        var buffer = MarkdownStreamingBuffer()
        buffer.append("~~~swift\r")
        buffer.append("\n")
        let line = String(repeating: "🧪abc", count: 80)
        for _ in 0..<500 {
            buffer.append(line)
            buffer.append("\r")
            buffer.append("\n")
        }
        XCTAssertTrue(buffer.chunks.isEmpty)

        buffer.append("~~~\r")
        XCTAssertTrue(buffer.chunks.isEmpty)
        buffer.append("\nAfter.")
        XCTAssertEqual(buffer.tail, "After.")
        XCTAssertEqual(buffer.chunks, ["~~~swift\r\n" + String(repeating: line + "\r\n", count: 500) + "~~~\r\n"])
        let blocks = MarkdownBlockParser.parse(buffer.chunks[0])
        XCTAssertEqual(blocks.first?.kind, .code(language: "swift", String(repeating: line + "\n", count: 499) + line))
    }

    func testStreamingProjectionKeepsSettledChunksAndAcceptsReplacements() {
        let projection = StreamingMarkdownProjection()
        let source = "## First finding\n\nUnfinished"
        let initial = projection.value(for: source)
        XCTAssertEqual(initial.chunks, ["## First finding\n\n"])
        XCTAssertEqual(initial.tail, "Unfinished")

        let appended = projection.value(for: source + " thought.\n\nNext")
        XCTAssertEqual(appended.chunks, ["## First finding\n\n", "Unfinished thought.\n\n"])
        XCTAssertEqual(appended.tail, "Next")

        let replaced = projection.value(for: "Replaced answer")
        XCTAssertTrue(replaced.chunks.isEmpty)
        XCTAssertEqual(replaced.tail, "Replaced answer")
    }

    func testLargeTextPiecesKeepAllUnicodeAndBoundTheLayoutInputs() {
        let source = String(repeating: "long **paragraph** with words 👩🏽‍💻.\r\n", count: 4_000) +
            String(repeating: "字", count: 10_000)
        let pieces = TranscriptTextBudget.pieces(source)
        XCTAssertEqual(pieces.joined(), source)
        XCTAssertTrue(pieces.allSatisfy { $0.utf8.count < TranscriptTextBudget.inlineBytes + 20 })
        XCTAssertGreaterThan(pieces.count, 30)
    }

    func testTextKitSizingIsFiniteAndWidthSensitive() throws {
        let view = TranscriptTextView(usingTextLayoutManager: true)
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        let source = String(repeating: "A long paragraph with regular wrapping. ", count: 95)
        view.attributedText = NSAttributedString(string: source, attributes: [.font: UIFont.systemFont(ofSize: 16)])
        XCTAssertNotNil(view.textLayoutManager)
        let narrow = view.transcriptSize(proposedWidth: 175)
        let wide = view.transcriptSize(proposedWidth: 350)
        XCTAssertGreaterThan(wide.height, 100)
        XCTAssertGreaterThan(narrow.height, wide.height * 1.5)
        XCTAssertEqual(wide, view.transcriptSize(proposedWidth: 350))
        XCTAssertEqual(.zero, view.transcriptSize(proposedWidth: 0))
        XCTAssertEqual(view.transcriptSize(proposedWidth: nil), view.transcriptSize(proposedWidth: .infinity))
        XCTAssertTrue(view.transcriptSize(proposedWidth: .infinity).height.isFinite)

        view.attributedText = NSAttributedString(string: "Short")
        let short = view.transcriptSize(proposedWidth: 350)
        XCTAssertLessThan(short.width, wide.width)
        XCTAssertLessThan(short.height, wide.height)
        XCTAssertNotNil(view.textLayoutManager)
    }
}
