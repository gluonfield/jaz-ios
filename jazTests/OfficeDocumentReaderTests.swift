import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import jaz

/// Office files in the file reader, drawn by the
/// desktop's own views from the file's bytes.
@MainActor
final class OfficeDocumentReaderTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var window: UIWindow?
    private var requests: [URLRequest] = []
    private var bytes: [String: Data] = [:]

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "OfficeDocumentReaderTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).office.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        bytes = [
            "/workspace/BOQ.xlsx": try fixture("workbook", "xlsx"),
            "/workspace/Statement.docx": try fixture("statement", "docx"),
            "/workspace/rates.csv": Data("Set,Rate\nSet 2500,418000\nSet 3000,502000\n".utf8),
            "/workspace/Broken.docx": Data("not a document".utf8),
        ]
        StubBackendURLProtocol.handler = { [unowned self] request in
            requests.append(request)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            let path = query?.first { $0.name == "path" }?.value ?? ""
            guard request.url?.path == "/v1/sessions/reader/file",
                  query?.first(where: { $0.name == "raw" })?.value == "1",
                  let data = bytes[path]
            else {
                XCTFail("An Office file is read once, as raw bytes: \(request.url?.absoluteString ?? "")")
                return (500, Data())
            }
            return (200, data)
        }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testASpreadsheetLinkOpensItsWorksheetAtItsCellsAndOtherSheetsAreATapAway() async throws {
        let web = try await open(FileReference(path: "/workspace/BOQ.xlsx", line: nil, sheet: "Line level cost -DG", range: "A21"))
        let opened = await web.value(of: "document.querySelector('[role=tab][aria-selected=true]')?.textContent", becomes: "Line level cost -DG")
        XCTAssertTrue(opened, "The link's worksheet is the one shown")
        let address = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-address').textContent") as? String
        XCTAssertEqual(address, "A21")
        let cell = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-formula-bar [role=textbox]').textContent") as? String
        XCTAssertEqual(cell, "Alternator 2500 kVA", "The link's cell is selected and scrolled into the grid")
        let visible = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=gridcell]')].some((cell) => cell.textContent === 'Alternator 2500 kVA')") as? Bool
        XCTAssertEqual(visible, true)
        let fits = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=gridcell]')].filter((cell) => cell.textContent).every((cell) => cell.querySelector('span').getBoundingClientRect().right <= cell.getBoundingClientRect().right + 0.5)") as? Bool
        XCTAssertEqual(fits, true, "A cell's text is laid out inside its column, as on desktop")
        let pans = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.spreadsheet-scroll')).touchAction") as? String
        XCTAssertEqual(pans, "pan-x pan-y", "A finger scrolls the grid")

        _ = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=tab]')].find((tab) => tab.textContent === 'Summary').click(); 0")
        let switched = await web.value(of: "[...document.querySelectorAll('[role=gridcell]')].map((cell) => cell.textContent).filter(Boolean).join(' ')", becomes: "Tender Harbour DC3 Sets 12")
        XCTAssertTrue(switched, "Another worksheet opens from its tab")
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(window?.trailingBarSymbols.contains("square.and.arrow.up") == true, "The open file can be shared or saved")
        attachPicture(of: window, named: "Spreadsheet in the file reader")
    }

    func testPresentationOpensAtLinkedSlideAndNavigatesWithoutReloading() async throws {
        let path = "/workspace/Review.pptx"
        bytes[path] = try fixture("yield", "pptx")
        let web = try await open(FileReference(path: path, line: nil, page: 3))
        let slide = "document.querySelector('[aria-label=Slide]')?.textContent"
        let opened = await web.value(of: slide + "?.includes('Next steps')", becomes: "true")
        guard opened else { return }
        _ = try await web.evaluateJavaScript("document.querySelector('[aria-label=\"Previous slide\"]').click(); 0")
        let moved = await web.value(of: slide + "?.includes('Output by month')", becomes: "true")
        XCTAssertTrue(moved)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(window?.trailingBarSymbols.contains("square.and.arrow.up") == true)
    }

    func testACommaSeparatedFileOpensAsAGrid() async throws {
        let web = try await open(FileReference(path: "/workspace/rates.csv", line: nil, range: "B3"))
        let opened = await web.value(of: "document.querySelector('.spreadsheet-address')?.textContent", becomes: "B3")
        XCTAssertTrue(opened)
        let cell = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-formula-bar [role=textbox]').textContent") as? String
        XCTAssertEqual(cell, "502000")
    }

    func testDocumentViewerBlocksNavigationAwayFromTheBundle() async throws {
        let web = try await open(FileReference(path: "/workspace/rates.csv", line: nil))
        let drawn = await web.value(of: "Boolean(document.querySelector('[role=gridcell]'))", becomes: "true")
        XCTAssertTrue(drawn)
        let page = try XCTUnwrap(Bundle.main.url(forResource: "document-viewer", withExtension: "html"))
        XCTAssertEqual(web.url, page)

        _ = try await web.evaluateJavaScript("location.assign('about:blank'); 0")
        let stayed = await settles { web.url == page && !web.isLoading }
        XCTAssertTrue(stayed)
        let stillDrawn = await web.value(of: "Boolean(document.querySelector('[role=gridcell]'))", becomes: "true")
        XCTAssertTrue(stillDrawn)
    }

    func testAWordDocumentIsLaidOutAsPagesAPhoneCanZoom() async throws {
        let web = try await open(FileReference(path: "/workspace/Statement.docx", line: nil))
        let text = "document.querySelector('iframe')?.contentDocument?.body?.innerText?.replace(/\\s+/g, ' ').trim()"
        let opened = await web.value(of: text, becomes: "Technical compliance statement Northfield Power offers twelve 2500 kVA sets for Harbour DC3.")
        XCTAssertTrue(opened)
        let viewport = try await web.evaluateJavaScript("document.querySelector('meta[name=viewport]').content") as? String
        XCTAssertEqual(viewport, "width=840", "The page is laid out whole on a phone")
        let policy = try await web.evaluateJavaScript("document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]').content") as? String
        XCTAssertTrue(policy?.contains("default-src 'none'") == true, "A document reaches no network")
        try await Task.sleep(for: .milliseconds(500))
        attachPicture(of: window, named: "Word document in the file reader")
    }

    func testAnUnreadableDocumentSaysSoAndAReloadReadsItAfresh() async throws {
        let reference = FileReference(path: "/workspace/Broken.docx", line: nil)
        let shown = try showInWindow(
            OfficeDocumentReaderView(sessionID: "reader", reference: reference).environment(connection),
            size: CGSize(width: 393, height: 852)
        )
        window = shown.window
        var error = ""
        for _ in 0..<40 where !error.contains("open document") {
            try await Task.sleep(for: .milliseconds(250))
            error = try recognizedText(in: try XCTUnwrap(window))
        }
        XCTAssertTrue(error.contains("open document"), error)
        XCTAssertTrue(error.contains("not a readable Word document"), error)
        XCTAssertTrue(error.contains("Try again"), error)

        bytes["/workspace/Broken.docx"] = bytes["/workspace/Statement.docx"]
        shown.host.rootView = OfficeDocumentReaderView(sessionID: "reader", reference: reference, reloadVersion: 1).environment(connection)
        let returned = await settle { self.window?.descendants(of: WKWebView.self).isEmpty == false }
        XCTAssertTrue(returned, "A reload downloads the file again")
        let web = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let reopened = await web.value(
            of: "document.querySelector('iframe')?.contentDocument?.body?.innerText?.includes('Technical compliance statement')",
            becomes: "true"
        )
        XCTAssertTrue(reopened, "A reload reads the file afresh")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(try recognizedText(in: try XCTUnwrap(window)).contains("open document"), "The error gives way to the document")
    }

    private func fixture(_ name: String, _ type: String) throws -> Data {
        try Data(contentsOf: try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: type)))
    }

    private func show(_ reference: FileReference) {
        let view = ThreadContentSheet(sessionID: "reader", destination: .file(reference))
            .environment(ThreadContextStore(connection: connection))
            .environment(connection)
            .environment(NavigationStore())
            .environment(SkillCatalogStore(connection: connection))
        window = try? showInWindow(view, size: CGSize(width: 393, height: 852)).window
        window?.overrideUserInterfaceStyle = .light
    }

    private func open(_ reference: FileReference) async throws -> WKWebView {
        show(reference)
        let appeared = await settle { self.window?.descendants(of: WKWebView.self).isEmpty == false }
        XCTAssertTrue(appeared, "The viewer opens once the file is downloaded")
        return try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        guard let window else { return false }
        return await layoutSettles(window, within: .seconds(10), until: condition)
    }

}
