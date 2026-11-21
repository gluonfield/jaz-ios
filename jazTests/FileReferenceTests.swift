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

    func testSpreadsheetLinksNameTheirWorksheetAndCells() throws {
        for (value, sheet, range) in [
            ("/workspace/BOQ.xlsx#Line%20level%20cost%20-DG!A21", "Line level cost -DG", "A21"),
            ("/workspace/BOQ.xlsx#'Tom''s sheet'!$b$7:$D$9", "Tom's sheet", "$B$7:$D$9"),
            ("/workspace/BOQ.xlsx#Summary", "Summary", nil),
            ("/workspace/BOQ.xlsx#C4", nil, "C4"),
            ("/workspace/rates.csv#B2:C3", nil, "B2:C3"),
        ] as [(String, String?, String?)] {
            let reference = try XCTUnwrap(FileReferenceParser.parse(value))
            XCTAssertEqual(reference.path, String(value.prefix { $0 != "#" }))
            XCTAssertEqual(reference.sheet, sheet, value)
            XCTAssertEqual(reference.range, range, value)
            XCTAssertEqual(FileReferenceParser.reference(from: try XCTUnwrap(FileReferenceParser.url(for: reference))), reference)
        }
        let linked = try XCTUnwrap(DocumentFileResolver.reference(
            from: try XCTUnwrap(URL(string: "Commercial/BOQ.xlsx#Line%20level%20cost%20-DG!A21")),
            relativeTo: "/workspace/tender/report.md"
        ))
        XCTAssertEqual(linked, FileReference(path: "/workspace/tender/Commercial/BOQ.xlsx", line: nil, sheet: "Line level cost -DG", range: "A21"))
        XCTAssertEqual(FileReferenceParser.parse("/workspace/notes.md#Summary")?.path, "/workspace/notes.md#Summary", "Only a spreadsheet's fragment names cells")
    }

    func testAViewsLinkOpensAFileBesideItsDataOrAnAddressOnTheWeb() throws {
        let data = "/workspace/tender one/status.json"
        XCTAssertEqual(DocumentFileResolver.viewLink("questions.md", relativeTo: data), .file(FileReference(path: "/workspace/tender one/questions.md", line: nil)))
        XCTAssertEqual(DocumentFileResolver.viewLink("Pack/Spec%20A.pdf#page=4", relativeTo: data), .file(FileReference(path: "/workspace/tender one/Pack/Spec A.pdf", line: nil, page: 4)))
        XCTAssertEqual(DocumentFileResolver.viewLink("/exports/Query sheet.xlsx#Queries!B7", relativeTo: data), .file(FileReference(path: "/exports/Query sheet.xlsx", line: nil, sheet: "Queries", range: "B7")))
        XCTAssertEqual(DocumentFileResolver.viewLink("https://example.com/a?b=1", relativeTo: data), .web(try XCTUnwrap(URL(string: "https://example.com/a?b=1"))))
        XCTAssertNil(DocumentFileResolver.viewLink("#top", relativeTo: data))
        XCTAssertNil(DocumentFileResolver.viewLink("next step", relativeTo: data), "Words without an extension are not a file")
        XCTAssertNil(DocumentFileResolver.viewLink("questions.md", relativeTo: nil), "A relative path needs the data's folder")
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
