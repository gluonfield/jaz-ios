import SwiftUI
import UIKit
import WebKit
import Vision
import XCTest
import PDFKit
@testable import jaz

@MainActor
final class DocumentReaderTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var files: ThreadContextStore!
    private var window: UIWindow?
    private var requests: [URLRequest] = []
    private var content = "# Field notes\n\nA **readable document**, with [another chapter](<chapter%20two.md>) and [Results](#results).\n\n## Results\n\n| Check | Result |\n| --- | --- |\n| Native reader | Ready |\n\n- Open files directly\n- Keep reading"
    private var status = 200
    private var rawFileData: Data?

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DocumentReaderTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).documents.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        files = ThreadContextStore(connection: connection)
        StubBackendURLProtocol.handler = { [unowned self] request in
            requests.append(request)
            guard request.url?.path == "/v1/sessions/reader/file" else {
                XCTFail("A document must not require repository or changes data: \(request.url?.path ?? "")")
                return (500, Data())
            }
            if status != 200 { return (status, Data(#"{"error":"File not found"}"#.utf8)) }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            let path = query?.first { $0.name == "path" }?.value ?? ""
            if query?.first(where: { $0.name == "raw" })?.value == "1" {
                if let rawFileData { return (200, rawFileData) }
                let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 60)).image { context in
                    UIColor.systemOrange.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
                }
                return (200, try XCTUnwrap(image.pngData()))
            }
            if DocumentFileResolver.isPDF(path) {
                return (200, try JSONEncoder().encode(SessionFileRead(path: path, size: rawFileData?.count ?? 0, binary: true)))
            }
            return (200, try JSONEncoder().encode(SessionFileRead(path: path, content: content, size: content.utf8.count)))
        }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
        TranscriptImageStore.shared.forgetSessionFiles(sessionID: "reader")
    }

    func testFileDestinationOpensRenderedMarkdownWithoutWorkspaceTabsOrRepositoryRequests() async throws {
        try show(reference: FileReference(path: "/workspace/docs/notes.md", line: nil))
        let settled1 = await settle { self.visibleText.contains("Field notes") }
        XCTAssertTrue(settled1)
        XCTAssertTrue(visibleText.contains("readable document"))
        XCTAssertFalse(visibleText.contains("# Field notes"))
        XCTAssertFalse(visibleText.contains("**readable document**"))
        XCTAssertTrue(window!.descendants(of: UISegmentedControl.self).isEmpty)
        XCTAssertTrue(window!.descendants(of: UITabBar.self).isEmpty)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        capture("Markdown document · iPhone")
    }

    func testPDFDestinationDownloadsAuthenticatedBytesAndRendersNativePages() async throws {
        rawFileData = pdfData()
        let path = "/workspace/Field notes/Review.PDF"
        try show(reference: FileReference(path: path, line: nil))
        let ready = await settle { self.window?.descendants(of: PDFView.self).first?.document?.pageCount == 2 }
        XCTAssertTrue(ready)
        let pdf = try XCTUnwrap(window?.descendants(of: PDFView.self).first)
        XCTAssertEqual(pdf.displayMode, .singlePageContinuous)
        XCTAssertGreaterThan(pdf.scaleFactor, 0)
        XCTAssertTrue(pdf.document?.page(at: 0)?.string?.contains("Native PDF preview") == true)
        try await Task.sleep(for: .milliseconds(150))
        let rendered = try screenText()
        XCTAssertTrue(rendered.contains("Native PDF preview"), rendered)
        XCTAssertFalse(rendered.contains("Binary file"), rendered)
        pdf.goToNextPage(nil)
        XCTAssertEqual(pdf.currentPage, pdf.document?.page(at: 1))
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, path)
        XCTAssertEqual(query?.first { $0.name == "raw" }?.value, "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    func testPDFLinkFromMarkdownOpensReferencedPageWithoutSendingFragmentToBackend() async throws {
        rawFileData = pdfData()
        content = "# Review\n\n[View page two](<reports/Review.PDF#page=2>)"
        try show(reference: FileReference(path: "/workspace/notes.md", line: nil))
        let ready = await settle { self.visibleText.contains("View page two") }
        XCTAssertTrue(ready)
        try activateLink { $0.fragment == "page=2" }
        let opened = await settle {
            guard let pdf = self.window?.descendants(of: PDFView.self).first else { return false }
            return pdf.currentPage == pdf.document?.page(at: 1)
        }
        XCTAssertTrue(opened)
        let request = try XCTUnwrap(requests.last)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "/workspace/reports/Review.PDF")
        XCTAssertEqual(query?.first { $0.name == "raw" }?.value, "1")
        XCTAssertEqual(requests.count, 2)
    }

    func testReplacingPDFFileAndSessionCancelsOldDownloadWithoutReplacingNewPages() async throws {
        let oldData = pdfData(title: "Old download")
        let newData = pdfData(title: "New download")
        var oldStarted = false
        var releaseOld: CheckedContinuation<Void, Never>?
        defer { releaseOld?.resume() }
        StubBackendURLProtocol.handler = { [unowned self] request in
            requests.append(request)
            if request.url?.path == "/v1/sessions/reader/file" {
                await withCheckedContinuation { continuation in
                    releaseOld = continuation
                    oldStarted = true
                }
                return (200, oldData)
            }
            XCTAssertEqual(request.url?.path, "/v1/sessions/next/file")
            return (200, newData)
        }
        let original = DocumentReaderView(sessionID: "reader", reference: FileReference(path: "/workspace/old.pdf", line: nil), onOpenFile: { _ in }, onOpenWebURL: { _ in })
        let shown = try showInWindow(original.environment(files).environment(connection), size: CGSize(width: 393, height: 852))
        window = shown.window
        let started = await settle { oldStarted }
        XCTAssertTrue(started)
        let replacement = DocumentReaderView(sessionID: "next", reference: FileReference(path: "/workspace/new.pdf", line: nil), onOpenFile: { _ in }, onOpenWebURL: { _ in })
        shown.host.rootView = replacement.environment(files).environment(connection)
        let opened = await settle {
            self.window?.descendants(of: PDFView.self).first?.document?.page(at: 0)?.string?.contains("New download") == true
        }
        XCTAssertTrue(opened)
        releaseOld?.resume()
        releaseOld = nil
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(window?.descendants(of: PDFView.self).first?.document?.page(at: 0)?.string?.contains("New download") == true)
        XCTAssertEqual(requests.count, 2)
    }

    func testPDFDownloadFailureCanRetryAndFailedReloadKeepsItsPages() async throws {
        rawFileData = pdfData()
        status = 404
        let root = PDFDocumentReaderView(sessionID: "reader", path: "/workspace/report.pdf")
        let shown = try showInWindow(root.environment(connection), size: CGSize(width: 393, height: 852))
        window = shown.window
        let failed = await settle { self.requests.count == 1 }
        XCTAssertTrue(failed)
        try await Task.sleep(for: .milliseconds(150))
        let error = try screenText()
        XCTAssertTrue(error.contains("open PDF"), error)
        XCTAssertTrue(error.contains("Try again"), error)

        status = 200
        shown.host.rootView = PDFDocumentReaderView(sessionID: "reader", path: "/workspace/report.pdf", reloadVersion: 1).environment(connection)
        let retried = await settle { self.window?.descendants(of: PDFView.self).first?.document?.pageCount == 2 }
        XCTAssertTrue(retried)
        let document = try XCTUnwrap(window?.descendants(of: PDFView.self).first?.document)

        status = 404
        shown.host.rootView = PDFDocumentReaderView(sessionID: "reader", path: "/workspace/report.pdf", reloadVersion: 2).environment(connection)
        let reloadFailed = await settle { self.requests.count == 3 }
        XCTAssertTrue(reloadFailed)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(window?.descendants(of: PDFView.self).first?.document === document)
        XCTAssertTrue(try screenText().contains("reload this file"))
    }

    func testOpenPDFOffersItsOriginalFileToShareOrSave() async throws {
        let original = pdfData()
        rawFileData = original
        try show(reference: FileReference(path: "/workspace/Field notes/Review.PDF", line: nil))
        let shown = await settle { self.barSymbols.contains("square.and.arrow.up") }
        XCTAssertTrue(shown, "\(barSymbols)")
        XCTAssertEqual(window?.descendants(of: PDFView.self).first?.document?.pageCount, 2)
        capture("PDF share button")
        let file = SharedPDF(data: original, name: "Review.PDF")
        let exported = try await file.exported(as: .pdf)
        XCTAssertEqual(exported, original)
        let provider = NSItemProvider()
        provider.register(file)
        XCTAssertEqual(provider.suggestedName, "Review.PDF")
    }

    func testInvalidPDFShowsReadableErrorInsteadOfBlankViewer() async throws {
        rawFileData = Data("This is not a PDF".utf8)
        try show(reference: FileReference(path: "/workspace/broken.pdf", line: nil))
        let loaded = await settle { self.requests.count == 1 }
        XCTAssertTrue(loaded)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(window?.descendants(of: PDFView.self).isEmpty == true)
        XCTAssertTrue(barSymbols.contains("ellipsis"), "\(barSymbols)")
        XCTAssertFalse(barSymbols.contains("square.and.arrow.up"), "Nothing to share without a PDF")
        let error = try screenText()
        XCTAssertTrue(error.contains("not a readable PDF"), error)
        XCTAssertTrue(error.contains("Try again"), error)
    }

    private func pdfData(title: String = "Native PDF preview") -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for title in [title, "Second PDF page"] {
                context.beginPage()
                (title as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }
    }

    func testLineReferenceUsesSourceAndOrdinaryTextStillOpens() async throws {
        content = "# Exact source\n\n**Unchanged source syntax**"
        try show(reference: FileReference(path: "/workspace/docs/notes.md", line: 3))
        let settled2 = await settle { self.files.sessionFiles[self.files.fileKey(sessionID: "reader", path: "/workspace/docs/notes.md")] != nil }
        XCTAssertTrue(settled2)
        try? await Task.sleep(for: .milliseconds(150))
        let source = try screenText()
        XCTAssertTrue(source.contains("# Exact source"), source)
        XCTAssertTrue(source.contains("**Unchanged source syntax**"), source)
        capture("Source line reference")
        window?.isHidden = true
        window?.rootViewController = nil
        content = "let answer = 42"
        try show(reference: FileReference(path: "/workspace/main.swift", line: nil))
        let settled3 = await settle { self.files.sessionFiles[self.files.fileKey(sessionID: "reader", path: "/workspace/main.swift")] != nil }
        XCTAssertTrue(settled3)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(try screenText().contains("answer"))
    }

    func testMissingFileShowsRecoverableError() async throws {
        status = 404
        try show(reference: FileReference(path: "/workspace/missing.md", line: nil))
        let settled4 = await settle { self.files.fileErrors[self.files.fileKey(sessionID: "reader", path: "/workspace/missing.md")] != nil }
        XCTAssertTrue(settled4)
        try? await Task.sleep(for: .milliseconds(150))
        let error = try screenText()
        XCTAssertTrue(error.contains("open file"), error)
        XCTAssertTrue(error.contains("Try again"), error)
        XCTAssertEqual(requests.count, 1)
        capture("Missing file")
    }

    func testFailedReloadKeepsDocumentAndShowsError() async throws {
        let path = "/workspace/docs/notes.md"
        try show(reference: FileReference(path: path, line: nil))
        let ready = await settle { self.visibleText.contains("Field notes") }
        XCTAssertTrue(ready)
        status = 404
        await files.loadFile(sessionID: "reader", path: path, force: true)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(visibleText.contains("Field notes"))
        let screen = try screenText()
        XCTAssertTrue(screen.contains("reload this file"), screen)
        XCTAssertTrue(screen.contains("File not found"), screen)
        XCTAssertEqual(requests.count, 2)
    }

    func testDocumentReaderAdaptsToDarkModeLargeTextAndTabletWidth() async throws {
        try show(reference: FileReference(path: "/workspace/notes.md", line: nil), size: CGSize(width: 820, height: 1080), largeText: true)
        window?.overrideUserInterfaceStyle = .dark
        let settled5 = await settle { self.visibleText.contains("Native reader") }
        XCTAssertTrue(settled5)
        for view in window!.descendants(of: UITextView.self) where !view.text.isEmpty {
            XCTAssertLessThanOrEqual(view.bounds.width, 776)
        }
        capture("Markdown document · iPad dark large text")
    }

    func testEmbeddedArtifactUsesExistingSandboxRenderer() async throws {
        content = "# Visual notes\n\n```jaz-artifact Route diagram\n<svg viewBox=\"0 0 200 60\"><text class=\"t\" x=\"10\" y=\"30\">Document to reader</text></svg>\n```"
        try show(reference: FileReference(path: "/workspace/visual.md", line: nil))
        let settled6 = await settle { !self.window!.descendants(of: WKWebView.self).isEmpty }
        XCTAssertTrue(settled6)
        let web = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let ready = await layoutSettles(window!, within: .seconds(8)) { !web.isLoading }
        XCTAssertTrue(ready)
        let policy = try await web.evaluateJavaScript("document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]')?.content") as? String
        XCTAssertTrue(policy?.contains("default-src 'none'") == true)
        let body = try await web.evaluateJavaScript("document.body.textContent") as? String
        XCTAssertTrue(body?.contains("Document to reader") == true)
        try? await Task.sleep(for: .milliseconds(300))
        capture("Embedded visualisation")
    }

    func testRelativeImageLoadsThroughAuthenticatedDocumentFolder() async throws {
        content = "# Chart\n\n![Our chart](<images/chart%20one.png>)"
        try show(reference: FileReference(path: "/workspace/Field notes/report.md", line: nil))
        let fetched = await settle { self.requests.count == 2 }
        XCTAssertTrue(fetched)
        let imageRequest = try XCTUnwrap(requests.last)
        let query = URLComponents(url: imageRequest.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "/workspace/Field notes/images/chart one.png")
        XCTAssertEqual(query?.first { $0.name == "raw" }?.value, "1")
        XCTAssertEqual(imageRequest.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    /// Desktop draws an SVG a document points at. UIKit has no decoder for
    /// one, so it used to show as a file row.
    func testRelativeSVGImageIsDrawnInItsOwnProportions() async throws {
        rawFileData = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><rect width="200" height="100" fill="red"/></svg>"#.utf8)
        content = "# Diagram\n\n![Flow](flow.svg)"
        try show(reference: FileReference(path: "/workspace/notes/report.md", line: nil))
        let source = TranscriptImageSource.sessionFile(sessionID: "reader", path: "/workspace/notes/flow.svg")
        let drawn = await layoutSettles(window!, within: .seconds(20)) {
            TranscriptImageStore.shared.cachedImage(for: source, tier: .inline) != nil
        }
        XCTAssertTrue(drawn, "The SVG beside the document was never drawn")
        let image = try XCTUnwrap(TranscriptImageStore.shared.cachedImage(for: source, tier: .inline))
        XCTAssertEqual(image.size, CGSize(width: 1_400, height: 700))

        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let centre = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 700, y: 350, width: 1, height: 1)))
        context?.draw(centre, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel, [255, 0, 0, 255], "The drawing should be the SVG's own red")
        capture("svg-in-document")
    }

    func testActivatingRelativeLinkPushesDocumentAndAnchorStaysInReader() async throws {
        try show(reference: FileReference(path: "/workspace/docs/notes.md", line: nil))
        let ready = await settle { self.visibleText.contains("Field notes") }
        XCTAssertTrue(ready)
        try activateLink { $0.fragment == "results" }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests.count, 1)
        try activateLink { $0.path.hasSuffix("chapter two.md") }
        let pushed = await settle { self.requests.count == 2 }
        XCTAssertTrue(pushed)
        let query = URLComponents(url: requests.last!.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "/workspace/docs/chapter two.md")
        capture("Linked document")
    }

    func testAnchorActivationScrollsToHeading() async throws {
        content = "# Report\n\n[Skip to results](#results)\n\n" + String(repeating: "A paragraph of field notes.\n\n", count: 40) + "## Results\n\nEnd section."
        try show(reference: FileReference(path: "/workspace/report.md", line: nil))
        let ready = await settle { self.visibleText.contains("Skip to results") }
        XCTAssertTrue(ready)
        let scroll = try XCTUnwrap(window!.descendants(of: UIScrollView.self).first { $0.isScrollEnabled && $0.contentSize.height > $0.bounds.height + 100 })
        try activateLink { $0.fragment == "results" }
        let moved = await settle { scroll.contentOffset.y > 100 }
        XCTAssertTrue(moved)
        XCTAssertEqual(requests.count, 1)
    }

    func testRelativeDocumentAndImagePathsKeepFolderSpacesAndLineNumbers() throws {
        let document = "/workspace/Field notes/report.md"
        for (target, expected, line) in [
            ("chapter%20two.md", "/workspace/Field notes/chapter two.md", nil),
            ("../images/chart%20one.png", "/workspace/images/chart one.png", nil),
            ("examples/code.swift:12", "/workspace/Field notes/examples/code.swift", 12),
            ("/other/notes.md", "/other/notes.md", nil),
        ] {
            let url = try XCTUnwrap(URL(string: target))
            let actual = try XCTUnwrap(DocumentFileResolver.reference(from: url, relativeTo: document))
            XCTAssertEqual(actual.path, expected)
            XCTAssertEqual(actual.line, line)
        }
        XCTAssertNil(DocumentFileResolver.reference(from: try XCTUnwrap(URL(string: "#results")), relativeTo: document))
        XCTAssertNil(DocumentFileResolver.reference(from: try XCTUnwrap(URL(string: "https://example.com/report.md")), relativeTo: document))
        XCTAssertEqual(DocumentFileResolver.anchor(for: "**Results** & next steps"), "results-next-steps")
        let parsed = MarkdownInlineStyle.attributedString("[Chapter](chapter%20two.md) · [Results](#results)", fontSize: 17, baseURL: URL(fileURLWithPath: document))
        let links = parsed.runs.compactMap(\.link)
        XCTAssertEqual(links.first?.absoluteURL.path, "/workspace/Field notes/chapter two.md")
        XCTAssertEqual(links.last?.relativeString, "#results")
    }

    func testAgentReportLinkShowsDocumentCardFromRelativePath() async throws {
        try showMessage("[Example project report](reports/project-report-example.md)") { _ in }
        let previewed = await settle { self.visibleText.contains("Field notes") }
        XCTAssertTrue(previewed)
        let query = URLComponents(url: try XCTUnwrap(requests.first?.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "reports/project-report-example.md")
        XCTAssertFalse(visibleText.contains("Example project report"))
        capture("Document card · iPhone")
    }

    func testHTMLLinkInsideChatReachesFileHandler() async throws {
        var opened: [FileReference] = []
        try showMessage("Open [the page](</workspace/My page.html>) here.") { opened.append($0) }
        let rendered = await settle { self.visibleText.contains("the page") }
        XCTAssertTrue(rendered)
        try activateLink { $0.path.hasSuffix("My page.html") }
        XCTAssertEqual(opened, [FileReference(path: "/workspace/My page.html")])
    }

    func testMarkdownOutsideMessagesKeepsReportLinksAsText() async throws {
        let view = BoundedMarkdownText(text: "[Example project report](reports/project-report-example.md)")
            .environment(\.transcriptSessionID, "reader")
            .environment(files)
            .environment(SkillCatalogStore(connection: connection))
        window = try showInWindow(view, size: CGSize(width: 393, height: 852)).window
        let rendered = await settle { self.visibleText.contains("Example project report") }
        XCTAssertTrue(rendered)
        XCTAssertTrue(requests.isEmpty)
    }

    func testRelativeLinkInsideChatSentenceOpensFileWithoutDocumentContext() async throws {
        var opened: [FileReference] = []
        try showMessage("Read [the report](reports/weekly%20update.md) first.") { opened.append($0) }
        let rendered = await settle { self.visibleText.contains("the report") }
        XCTAssertTrue(rendered)
        XCTAssertTrue(requests.isEmpty)
        try activateLink { $0.path.hasSuffix("weekly update.md") }
        XCTAssertEqual(opened, [FileReference(path: "reports/weekly update.md", line: nil)])
    }

    func testDocumentCardsFollowTheParagraphRule() throws {
        for (prose, path, label) in [
            ("[Example](reports/example.md)", "reports/example.md", "Example"),
            ("[Report](</workspace/My report.md>)", "/workspace/My report.md", "Report"),
            ("/workspace/report.md", "/workspace/report.md", ""),
            ("docs/report.markdown", "docs/report.markdown", ""),
            ("file:///workspace/report.md", "/workspace/report.md", ""),
        ] {
            let link = try XCTUnwrap(DocumentFileResolver.documentLink(in: prose), prose)
            XCTAssertEqual(link.reference.path, path)
            XCTAssertEqual(link.label, label)
        }
        for prose in [
            "See notes.md",
            "Read [the report](report.md) first.",
            "[Report](https://example.com/report.md)",
            "[@Weekly report](report.md)",
            "[$writer](skills/writer.md)",
            "[Code](report.swift)",
            "[Line](/workspace/report.md:12)",
            "**notes.md**",
            "`notes.md`",
            "[One](a.md)\n[Two](b.md)",
        ] {
            XCTAssertNil(DocumentFileResolver.documentLink(in: prose), prose)
        }
        XCTAssertEqual(DocumentFileResolver.reference(from: try XCTUnwrap(URL(string: "reports/a.md")), relativeTo: nil)?.path, "reports/a.md")
        XCTAssertNil(DocumentFileResolver.reference(from: try XCTUnwrap(URL(string: "20261109T180806-d0a0d0a4")), relativeTo: nil))
        XCTAssertEqual(DocumentFileResolver.documentPreview("Intro\n```jaz-artifact Chart\n<svg/>\n```"), "Intro\n")
    }

    private func showMessage(_ text: String, opened: @escaping (FileReference) -> Void) throws {
        let view = BoundedMarkdownText(text: text, documentCards: true, onOpenFileReference: opened)
            .environment(\.transcriptSessionID, "reader")
            .environment(files)
            .environment(SkillCatalogStore(connection: connection))
        let result = try showInWindow(view, size: CGSize(width: 393, height: 852))
        window = result.window
        window?.overrideUserInterfaceStyle = .light
    }

    private func show(reference: FileReference, size: CGSize = CGSize(width: 393, height: 852), largeText: Bool = false) throws {
        let view = ThreadContentSheet(sessionID: "reader", destination: .file(reference))
            .environment(files)
            .environment(connection)
            .environment(NavigationStore())
            .environment(SkillCatalogStore(connection: connection))
            .environment(\.dynamicTypeSize, largeText ? .accessibility2 : .large)
        let result = try showInWindow(view, size: size)
        window = result.window
        window?.overrideUserInterfaceStyle = .light
    }

    private var visibleText: String {
        guard let window else { return "" }
        return (window.descendants(of: UITextView.self).map { $0.text ?? "" } +
            window.descendants(of: UILabel.self).map { $0.text ?? "" } +
            window.descendants(of: UIButton.self).map { $0.titleLabel?.text ?? $0.accessibilityLabel ?? "" }).joined(separator: "\n")
    }

    /// The SF Symbol names of the navigation bar's trailing items.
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
        await layoutSettles(window!, until: condition)
    }

    private func activateLink(where matches: (URL) -> Bool) throws {
        for view in window!.descendants(of: UITextView.self) {
            var link: URL?
            view.attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: view.attributedText.length)) { value, _, _ in
                if let url = value as? URL, matches(url) { link = url }
            }
            if let link, let coordinator = view.delegate as? SelectableText.Coordinator {
                coordinator.openURL(link)
                return
            }
        }
        XCTFail("Expected an actionable native Markdown link")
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
