import XCTest
@testable import jaz

final class FileReferenceTests: XCTestCase {
    func testPDFLocationsStaySeparateFromPathsAcrossLinkForms() throws {
        for value in ["/workspace/My%20report.PDF#page=2&text=quoted%20words", "file:///workspace/My%20report.PDF#page=2"] {
            let reference = try XCTUnwrap(FileReferenceParser.reference(from: try XCTUnwrap(URL(string: value))))
            XCTAssertEqual(reference.path, "/workspace/My report.PDF")
            XCTAssertEqual(reference.page, 2)
            XCTAssertNil(reference.line)
            XCTAssertEqual(FileReferenceParser.reference(from: try XCTUnwrap(FileReferenceParser.url(for: reference))), reference)
        }
        let raw = try XCTUnwrap(FileReferenceParser.parse("/workspace/report.pdf#page=2"))
        XCTAssertEqual(raw.path, "/workspace/report.pdf")
        XCTAssertEqual(raw.page, 2)
        XCTAssertEqual(raw.display, "/workspace/report.pdf#page=2")
        let relative = try XCTUnwrap(DocumentFileResolver.reference(from: try XCTUnwrap(URL(string: "reports/Review.PDF#page=2")), relativeTo: "/workspace/notes.md"))
        XCTAssertEqual(relative, FileReference(path: "/workspace/reports/Review.PDF", line: nil, page: 2))
    }

    func testPDFLocationRejectsInvalidPageNumbersAndKeepsSourceLines() throws {
        for page in ["0", "-1", "two", "999999999999999999999999999999"] {
            let reference = try XCTUnwrap(FileReferenceParser.parse("/workspace/report.pdf#page=\(page)"))
            XCTAssertEqual(reference.path, "/workspace/report.pdf")
            XCTAssertNil(reference.page)
        }
        XCTAssertEqual(FileReferenceParser.parse("/workspace/source.swift:12"), FileReference(path: "/workspace/source.swift", line: 12))
        for (source, path, page) in [
            ("/workspace/report.pdf#page=2", "/workspace/report.pdf", 2),
            ("/workspace/file.pdfx", "/workspace/file.pdfx", nil),
            ("/workspace/notes.md#heading", "/workspace/notes.md", nil)
        ] {
            let linked = FileReferenceParser.markdownLinkifyFileReferences(in: "Read \(source) first.")
            let rendered = try AttributedString(markdown: linked)
            let url = try XCTUnwrap(rendered.runs.compactMap(\.link).first)
            let reference = try XCTUnwrap(FileReferenceParser.reference(from: url))
            XCTAssertEqual(reference.path, path)
            XCTAssertEqual(reference.page, page)
        }
    }
}
