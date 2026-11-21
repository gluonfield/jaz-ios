import SwiftUI
import UIKit
import Vision
import WebKit
import XCTest
@testable import jaz

/// Spreadsheets and Word documents in the file reader, drawn by the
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
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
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
                XCTFail("A spreadsheet or Word document is read once, as its raw bytes: \(request.url?.absoluteString ?? "")")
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
        let opened = await value("document.querySelector('[role=tab][aria-selected=true]')?.textContent", in: web, becomes: "Line level cost -DG")
        XCTAssertTrue(opened, "The link's worksheet is the one shown")
        let address = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-address').textContent") as? String
        XCTAssertEqual(address, "A21")
        let cell = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-formula-bar textarea').value") as? String
        XCTAssertEqual(cell, "Alternator 2500 kVA", "The link's cell is selected and scrolled into the grid")
        let visible = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=gridcell]')].some((cell) => cell.textContent === 'Alternator 2500 kVA')") as? Bool
        XCTAssertEqual(visible, true)
        let fits = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=gridcell]')].filter((cell) => cell.textContent).every((cell) => cell.querySelector('span').getBoundingClientRect().right <= cell.getBoundingClientRect().right + 0.5)") as? Bool
        XCTAssertEqual(fits, true, "A cell's text is laid out inside its column, as on desktop")
        let pans = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.spreadsheet-scroll')).touchAction") as? String
        XCTAssertEqual(pans, "pan-x pan-y", "A finger scrolls the grid")

        _ = try await web.evaluateJavaScript("[...document.querySelectorAll('[role=tab]')].find((tab) => tab.textContent === 'Summary').click(); 0")
        let switched = await value("[...document.querySelectorAll('[role=gridcell]')].map((cell) => cell.textContent).filter(Boolean).join(' ')", in: web, becomes: "Tender Harbour DC3 Sets 12")
        XCTAssertTrue(switched, "Another worksheet opens from its tab")
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(barSymbols.contains("square.and.arrow.up"), "The open file can be shared or saved")
        capture("Spreadsheet in the file reader")
    }

    func testACommaSeparatedFileOpensAsAGrid() async throws {
        let web = try await open(FileReference(path: "/workspace/rates.csv", line: nil, range: "B3"))
        let opened = await value("document.querySelector('.spreadsheet-address')?.textContent", in: web, becomes: "B3")
        XCTAssertTrue(opened)
        let cell = try await web.evaluateJavaScript("document.querySelector('.spreadsheet-formula-bar textarea').value") as? String
        XCTAssertEqual(cell, "502000")
    }

    func testAWordDocumentIsLaidOutAsPagesAPhoneCanZoom() async throws {
        let web = try await open(FileReference(path: "/workspace/Statement.docx", line: nil))
        let text = "document.querySelector('iframe')?.contentDocument?.body?.innerText?.replace(/\\s+/g, ' ').trim()"
        let opened = await value(text, in: web, becomes: "Technical compliance statement Northfield Power offers twelve 2500 kVA sets for Harbour DC3.")
        XCTAssertTrue(opened)
        let viewport = try await web.evaluateJavaScript("document.querySelector('meta[name=viewport]').content") as? String
        XCTAssertEqual(viewport, "width=840", "The page is laid out whole on a phone")
        let policy = try await web.evaluateJavaScript("document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]').content") as? String
        XCTAssertTrue(policy?.contains("default-src 'none'") == true, "A document reaches no network")
        try await Task.sleep(for: .milliseconds(500))
        capture("Word document in the file reader")
    }

    func testAnUnreadableDocumentSaysSoAndAReloadReadsItAfresh() async throws {
        let reference = FileReference(path: "/workspace/Broken.docx", line: nil)
        let shown = try showInWindow(
            OfficeDocumentReaderView(sessionID: "reader", reference: reference).environment(connection),
            size: CGSize(width: 393, height: 852)
        )
        window = shown.window
        var error = ""
        for _ in 0..<40 where !error.contains("open file") {
            try await Task.sleep(for: .milliseconds(250))
            error = try screenText()
        }
        XCTAssertTrue(error.contains("open file"), error)
        XCTAssertTrue(error.contains("not a readable Word document"), error)
        XCTAssertTrue(error.contains("Try again"), error)

        bytes["/workspace/Broken.docx"] = bytes["/workspace/Statement.docx"]
        shown.host.rootView = OfficeDocumentReaderView(sessionID: "reader", reference: reference, reloadVersion: 1).environment(connection)
        let web = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let reopened = await value(
            "document.querySelector('iframe')?.contentDocument?.body?.innerText?.includes('Technical compliance statement')",
            in: web,
            becomes: "true"
        )
        XCTAssertTrue(reopened, "A reload reads the file afresh")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(try screenText().contains("open file"), "The error gives way to the document")
    }

    private func screenText() throws -> String {
        let window = try XCTUnwrap(window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(image.cgImage)).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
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

    private var barSymbols: [String] {
        guard let window else { return [] }
        return window.descendants(of: UINavigationBar.self)
            .flatMap { $0.items ?? [] }
            .flatMap { $0.trailingItemGroups.flatMap(\.barButtonItems) }
            .compactMap { item in
                let description = item.image?.description ?? ""
                guard let range = description.range(of: "symbol(system: ") else { return nil }
                return String(description[range.upperBound...].prefix { $0 != ")" })
            }
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        guard let window else { return false }
        return await layoutSettles(window, within: .seconds(10), until: condition)
    }

    private func value(_ script: String, in web: WKWebView, becomes expected: String) async -> Bool {
        var last = ""
        for _ in 0..<200 {
            last = ((try? await web.evaluateJavaScript("String(\(script))")) as? String) ?? ""
            if last == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Expected \"\(expected)\", the page gives \"\(last)\"")
        return false
    }

    private func capture(_ name: String) {
        guard let window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
