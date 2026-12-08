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

    func testPreparedInlinePreservesMarkdownAcrossLayoutPieces() throws {
        let emphasis = String(repeating: "emphasis 👩🏽‍💻 ", count: 800).trimmingCharacters(in: .whitespaces)
        let code = String(repeating: "inline-code ", count: 500).trimmingCharacters(in: .whitespaces)
        let label = String(repeating: "link label ", count: 400).trimmingCharacters(in: .whitespaces)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/report"))
        let source = "**" + emphasis + "** `" + code + "` [" + label + "](\(url.absoluteString)) \\(x^2\\)"
        let prepared = MarkdownInlineRequest(source: source, baseURL: nil, skills: []).prepare()
        var strong = ""
        var monospace = ""
        var linked = ""
        var math: [String] = []
        for row in prepared {
            switch row {
            case let .math(expression):
                math.append(expression)
            case let .text(fragments):
                XCTAssertLessThanOrEqual(fragments.map(\.text).joined().utf8.count, TranscriptTextBudget.inlineBytes)
                for case let .syntax(syntax) in fragments {
                    for run in syntax.runs {
                        let text = String(syntax[run.range].characters)
                        if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { strong += text }
                        if run.inlinePresentationIntent?.contains(.code) == true { monospace += text }
                        if run.link == url { linked += text }
                    }
                }
            }
        }
        XCTAssertEqual(strong, emphasis)
        XCTAssertEqual(monospace, code)
        XCTAssertEqual(linked, label)
        XCTAssertEqual(math, ["x^2"])
    }

    func testReplacedPreparationCancelsOldWorkAndDisplaysOnlyNewResult() async throws {
        let started = expectation(description: "old parse started")
        let cancelled = expectation(description: "old parse observed cancellation")
        let oldResult = "Old prepared paragraph"
        let newResult = "New prepared paragraph"

        let prepare: @Sendable (String) -> String = { input in
            guard input == "old" else { return newResult }
            started.fulfill()
            let deadline = ContinuousClock.now + .seconds(2)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if Task.isCancelled { cancelled.fulfill() }
            return oldResult
        }
        func content(for input: String) -> some View {
            PreparedMarkdownContent(input: input, prepare: prepare) { result in
                SelectableText(text: AttributedString(result ?? "Preparing"))
            }
        }

        let (window, host) = try showInWindow(content(for: "old"), size: CGSize(width: 390, height: 480))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        await fulfillment(of: [started], timeout: 3)
        host.rootView = content(for: "new")
        let displayed = await layoutSettles(host.view) {
            window.descendants(of: TranscriptTextView.self).contains { $0.text == newResult }
        }
        XCTAssertTrue(displayed)
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertFalse(window.descendants(of: TranscriptTextView.self).contains { $0.text == oldResult })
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
