import SwiftUI
import UIKit
import WebKit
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
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).documents.invalid/#/connect?key=test-token")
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
        attachPicture(of: window, named: "Markdown document · iPhone")
    }

    func testImageLinkFromMarkdownOpensZoomableOriginalInsteadOfBinaryMetadata() async throws {
        content = "[Full size](<plots/a%20%2B%20b.PNG>)"
        try show(reference: FileReference(path: "/workspace/notes.md"))
        let ready = await settle { self.visibleText.contains("Full size") }
        XCTAssertTrue(ready)
        try activateLink { $0.path.hasSuffix(".PNG") }
        let opened = await settle { self.window?.descendants(of: ZoomingImageView.self).first != nil }
        let request = try XCTUnwrap(requests.last)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "/workspace/plots/a + b.PNG")
        XCTAssertEqual(query?.first { $0.name == "raw" }?.value, "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(opened)
        let view = try XCTUnwrap(window?.descendants(of: ZoomingImageView.self).first)
        XCTAssertGreaterThan(view.contentSize.width, 0)
        view.setZoomScale(2, animated: false)
        XCTAssertEqual(view.zoomScale, 2)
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
        let rendered = try recognizedText(in: try XCTUnwrap(window))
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
        let error = try recognizedText(in: try XCTUnwrap(window))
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
        XCTAssertTrue(try recognizedText(in: try XCTUnwrap(window)).contains("reload this file"))
    }

    func testOpenPDFOffersItsOriginalFileToShareOrSave() async throws {
        let original = pdfData()
        rawFileData = original
        try show(reference: FileReference(path: "/workspace/Field notes/Review.PDF", line: nil))
        let shown = await settle { (self.window?.trailingBarSymbols ?? []).contains("square.and.arrow.up") }
        XCTAssertTrue(shown, "\(window?.trailingBarSymbols ?? [])")
        XCTAssertEqual(window?.descendants(of: PDFView.self).first?.document?.pageCount, 2)
        attachPicture(of: window, named: "PDF share button")
        let file = SharedFile(data: original, name: "Review.PDF")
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
        XCTAssertTrue(window?.trailingBarSymbols.contains("ellipsis") == true, "\(window?.trailingBarSymbols ?? [])")
        XCTAssertFalse(window?.trailingBarSymbols.contains("square.and.arrow.up") == true, "Nothing to share without a PDF")
        let error = try recognizedText(in: try XCTUnwrap(window))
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
        let source = try recognizedText(in: try XCTUnwrap(window))
        XCTAssertTrue(source.contains("# Exact source"), source)
        XCTAssertTrue(source.contains("**Unchanged source syntax**"), source)
        attachPicture(of: window, named: "Source line reference")
        window?.isHidden = true
        window?.rootViewController = nil
        content = "let answer = 42"
        try show(reference: FileReference(path: "/workspace/main.swift", line: nil))
        let settled3 = await settle { self.files.sessionFiles[self.files.fileKey(sessionID: "reader", path: "/workspace/main.swift")] != nil }
        XCTAssertTrue(settled3)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(try recognizedText(in: try XCTUnwrap(window)).contains("answer"))
    }

    func testMissingFileShowsRecoverableError() async throws {
        status = 404
        try show(reference: FileReference(path: "/workspace/missing.md", line: nil))
        let settled4 = await settle { self.files.fileErrors[self.files.fileKey(sessionID: "reader", path: "/workspace/missing.md")] != nil }
        XCTAssertTrue(settled4)
        try? await Task.sleep(for: .milliseconds(150))
        let error = try recognizedText(in: try XCTUnwrap(window))
        XCTAssertTrue(error.contains("open file"), error)
        XCTAssertTrue(error.contains("Try again"), error)
        XCTAssertEqual(requests.count, 1)
        attachPicture(of: window, named: "Missing file")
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
        let screen = try recognizedText(in: try XCTUnwrap(window))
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
        attachPicture(of: window, named: "Markdown document · iPad dark large text")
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
        attachPicture(of: window, named: "Embedded visualisation")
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
        attachPicture(of: window, named: "svg-in-document")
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
        attachPicture(of: window, named: "Linked document")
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
        attachPicture(of: window, named: "Document card · iPhone")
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
        XCTAssertEqual(DocumentFileResolver.documentPreview("Intro\n~~~jaz-artifact Chart\n<svg/>\n~~~"), "Intro\n")
        XCTAssertEqual(DocumentFileResolver.documentPreview("Intro\n~~~~jaz-artifact\n<svg/>\n~~~~"), "Intro\n")
        XCTAssertEqual(DocumentFileResolver.documentPreview("Intro\r\n~~~jaz-artifact Chart\r\n<svg/>\r\n~~~"), "Intro\r\n")
    }

    func testTildeJazArtifactFromDesignDocRendersVisuallyWithThemeAndSizing() async throws {
        content = """
        ## 3. Target Architecture

        Intro prose before diagram.

        ~~~jaz-artifact Jaz & Jaz Cloud Unified Artifacts and Desktop Apps Architecture
        <svg viewBox="0 0 760 360" role="img" aria-label="Architecture diagram showing Jaz Desktop/Web/iOS clients, jaz-control API and Postgres/GCS storage, a separate cookieless per-app content origin, and capability bridges for storage, AI, tools, and Desktop OS permissions">
          <defs>
            <marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M0 0L10 5L0 10z" style="fill:var(--color-ink-3)"/>
            </marker>
          </defs>

          <g class="c-blue">
            <rect x="16" y="20" width="210" height="144" rx="10" stroke-width="1"/>
            <text class="th" x="121" y="44" text-anchor="middle">Jaz Clients (Desktop / Web / iOS)</text>
            <text class="ts" x="121" y="68" text-anchor="middle">Thread ArtifactBlock (Publish/Remix)</text>
            <text class="ts" x="121" y="88" text-anchor="middle">Apps Library (/apps &amp; Space tab)</text>
            <text class="ts" x="121" y="108" text-anchor="middle">Boards Grid (pinned app tiles)</text>
            <text class="ts" x="121" y="128" text-anchor="middle">Desktop App Window (windowKind=app)</text>
            <text class="ts" x="121" y="148" text-anchor="middle">Preflight + Version-Locked Permissions</text>
          </g>

          <g class="c-purple">
            <rect x="276" y="20" width="220" height="144" rx="10" stroke-width="1"/>
            <text class="th" x="386" y="44" text-anchor="middle">Control Origin (api.jaz.chat)</text>
            <text class="ts" x="386" y="68" text-anchor="middle">OIDC Session &amp; Org/Space RBAC</text>
            <text class="ts" x="386" y="88" text-anchor="middle">/v1/apps CRUD, Publish, Remix</text>
            <text class="ts" x="386" y="108" text-anchor="middle">/v1/apps/{id}/kv (Personal/Shared)</text>
            <text class="ts" x="386" y="128" text-anchor="middle">/v1/apps/{id}/ai (Viewer-Billed LLM)</text>
            <text class="ts" x="386" y="148" text-anchor="middle">/v1/apps/{id}/tools (Scoped MCP Proxy)</text>
          </g>

          <g class="c-gray">
            <rect x="546" y="20" width="198" height="144" rx="10" stroke-width="1"/>
            <text class="th" x="645" y="44" text-anchor="middle">Durable Cloud State</text>
            <text class="ts" x="645" y="72" text-anchor="middle">Postgres 16:</text>
            <text class="ts" x="645" y="90" text-anchor="middle">apps, app_acl,</text>
            <text class="ts" x="645" y="106" text-anchor="middle">app_kv, app_grants</text>
            <text class="ts" x="645" y="132" text-anchor="middle">Private GCS Bucket:</text>
            <text class="ts" x="645" y="150" text-anchor="middle">orgs/{org}/apps/{id}/v{n}/*</text>
          </g>

          <g class="c-teal">
            <rect x="16" y="216" width="340" height="124" rx="10" stroke-width="1"/>
            <text class="th" x="186" y="240" text-anchor="middle">Cookieless Content Origin (&lt;app-id&gt;.jaz.site)</text>
            <text class="ts" x="186" y="264" text-anchor="middle">Separate registrable domain · Zero cookies · noindex</text>
            <text class="ts" x="186" y="284" text-anchor="middle">HTTP-header CSP · Reject Service-Worker: script</text>
            <text class="ts" x="186" y="304" text-anchor="middle">HTML direct or Pure Jaz Markdown Viewer (/.jaz/)</text>
            <text class="ts" x="186" y="324" text-anchor="middle">Short-lived app ticket for org/Space auth (0 sandbox pods)</text>
          </g>

          <g class="c-amber">
            <rect x="406" y="216" width="338" height="124" rx="10" stroke-width="1"/>
            <text class="th" x="575" y="240" text-anchor="middle">Desktop Runtime &amp; Local Bridge (Electron Only)</text>
            <text class="ts" x="575" y="264" text-anchor="middle">Tier 0: Sandboxed UI + Assets (Web/Desktop/iOS)</text>
            <text class="ts" x="575" y="284" text-anchor="middle">Tier 1: window.jaz.storage / ai / tools (postMessage proxy)</text>
            <text class="ts" x="575" y="304" text-anchor="middle">Tier 2: Native window, tray, notifications, shortcuts</text>
            <text class="ts" x="575" y="324" text-anchor="middle">Tier 3: Scoped folder / MachineBridge (org/self-only)</text>
          </g>

          <path class="arr" d="M226 92H274" marker-end="url(#arr)"/>
          <path class="arr" d="M496 92H544" marker-end="url(#arr)"/>
          <path class="arr" d="M121 164V214" marker-end="url(#arr)"/>
          <path class="arr" d="M356 278H404" marker-end="url(#arr)"/>
          <path class="arr" d="M386 164V192H230V214" marker-end="url(#arr)"/>
          <path class="arr" d="M645 164V192H280V214" marker-end="url(#arr)"/>
        </svg>
        ~~~

        Trailing prose after diagram.
        """

        try show(reference: FileReference(path: "/workspace/design.md", line: nil))
        let mounted = await layoutSettles(window!, within: .seconds(8)) {
            self.window?.descendants(of: WKWebView.self).count == 1
        }
        XCTAssertTrue(mounted)
        let web = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let loaded = await layoutSettles(window!, within: .seconds(8)) {
            !web.isLoading && web.bounds.height > 120 && web.bounds.height < 165
        }
        XCTAssertTrue(loaded, "Expected SVG artifact to auto-size tightly around its 760x360 ratio, got height \(web.bounds.height)")
        try? await Task.sleep(for: .milliseconds(220))

        // Raw SVG source must never leak into native prose text.
        XCTAssertTrue(visibleText.contains("Intro prose before diagram."))
        XCTAssertTrue(visibleText.contains("Trailing prose after diagram."))
        XCTAssertFalse(visibleText.contains("marker id=\"arr\""))
        XCTAssertFalse(visibleText.contains("viewBox"))
        XCTAssertFalse(visibleText.contains("Desktop OS permissions"))
        XCTAssertFalse(visibleText.contains("~~~jaz-artifact"))
        let renderedCard = try recognizedText(in: try XCTUnwrap(window))
        XCTAssertTrue(renderedCard.contains("Unified Artifacts"), renderedCard)
        XCTAssertTrue(renderedCard.contains("Expand"), renderedCard)

        // Verify CSP, responsive mobile viewport scaling, and Jaz light theme CSS ramps.
        let rawMetrics = try await web.evaluateJavaScript("""
            (() => {
              const svg = document.querySelector('svg');
              const rect = svg ? svg.getBoundingClientRect() : null;
              const style = (selector) => {
                const el = document.querySelector(selector);
                return el ? getComputedStyle(el) : null;
              };
              return {
                csp: document.querySelector('meta[http-equiv="Content-Security-Policy"]')?.content || '',
                viewport: document.querySelector('meta[name="viewport"]')?.content || '',
                innerWidth: window.innerWidth,
                scrollWidth: document.documentElement.scrollWidth,
                offsetHeight: document.documentElement.offsetHeight,
                svgWidth: rect ? rect.width : 0,
                svgHeight: rect ? rect.height : 0,
                blueFill: style('.c-blue > rect')?.fill || '',
                blueStroke: style('.c-blue > rect')?.stroke || '',
                blueText: style('.c-blue .th')?.fill || '',
                purpleFill: style('.c-purple > rect')?.fill || '',
                grayFill: style('.c-gray > rect')?.fill || '',
                tealFill: style('.c-teal > rect')?.fill || '',
                amberFill: style('.c-amber > rect')?.fill || '',
                arrStroke: style('.arr')?.stroke || '',
                arrFill: style('.arr')?.fill || '',
                thWeight: style('.th')?.fontWeight || ''
              };
            })()
            """)
        let metrics = try XCTUnwrap(rawMetrics as? [String: Any])

        XCTAssertTrue((metrics["csp"] as? String)?.contains("default-src 'none'") == true)
        XCTAssertTrue((metrics["viewport"] as? String)?.contains("width=device-width") == true)

        let innerWidth = (metrics["innerWidth"] as? NSNumber)?.doubleValue ?? 0
        let scrollWidth = (metrics["scrollWidth"] as? NSNumber)?.doubleValue ?? 0
        let svgWidth = (metrics["svgWidth"] as? NSNumber)?.doubleValue ?? 0
        let svgHeight = (metrics["svgHeight"] as? NSNumber)?.doubleValue ?? 0
        XCTAssertGreaterThan(svgWidth, 250)
        XCTAssertLessThanOrEqual(scrollWidth, innerWidth + 1)
        let expectedHeight = svgWidth * (360.0 / 760.0)
        XCTAssertEqual(svgHeight, expectedHeight, accuracy: 3.0)
        XCTAssertEqual(Double(web.bounds.height), ceil(expectedHeight), accuracy: 4.0)

        XCTAssertEqual(metrics["blueFill"] as? String, "rgb(230, 241, 251)")
        XCTAssertEqual(metrics["blueStroke"] as? String, "rgb(24, 95, 165)")
        XCTAssertEqual(metrics["blueText"] as? String, "rgb(4, 44, 83)")
        XCTAssertEqual(metrics["purpleFill"] as? String, "rgb(238, 237, 254)")
        XCTAssertEqual(metrics["grayFill"] as? String, "rgb(241, 239, 232)")
        XCTAssertEqual(metrics["tealFill"] as? String, "rgb(225, 245, 238)")
        XCTAssertEqual(metrics["amberFill"] as? String, "rgb(250, 238, 218)")
        XCTAssertEqual(metrics["arrFill"] as? String, "none")
        XCTAssertFalse((metrics["arrStroke"] as? String ?? "").isEmpty)
        XCTAssertEqual(metrics["thWeight"] as? String, "500")
        attachPicture(of: window, named: "Design doc tilde SVG artifact · light")

        // Switch to dark mode and confirm dark theme ramp tokens apply.
        window?.overrideUserInterfaceStyle = .dark
        let darkApplied = await layoutSettles(window!, within: .seconds(8)) {
            !web.isLoading
        }
        XCTAssertTrue(darkApplied)
        let darkReloaded = await waitForDarkBlueFill(in: web)
        XCTAssertTrue(darkReloaded, "Expected dark-mode .c-blue fill token to apply inside WKWebView")
        let darkText = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.c-blue .th')).fill") as? String
        XCTAssertEqual(darkText, "rgb(230, 241, 251)")
        attachPicture(of: window, named: "Design doc tilde SVG artifact · dark")

        // Verify responsive scaling on iPad width (820x1080) fills the reading column cleanly.
        window?.isHidden = true
        window?.rootViewController = nil
        try show(reference: FileReference(path: "/workspace/design.md", line: nil), size: CGSize(width: 820, height: 1080))
        let mountedPad = await layoutSettles(window!, within: .seconds(8)) {
            self.window?.descendants(of: WKWebView.self).count == 1
        }
        XCTAssertTrue(mountedPad)
        let padWeb = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let padSized = await layoutSettles(window!, within: .seconds(8)) {
            !padWeb.isLoading && padWeb.bounds.height > 280 && padWeb.bounds.height < 380
        }
        XCTAssertTrue(padSized, "Expected iPad SVG artifact height around 320-340pt, got \(padWeb.bounds.height)")
        try? await Task.sleep(for: .milliseconds(220))
        let rawPadMetrics = try await padWeb.evaluateJavaScript("""
            (() => {
              const svg = document.querySelector('svg');
              const rect = svg ? svg.getBoundingClientRect() : null;
              return {
                innerWidth: window.innerWidth,
                scrollWidth: document.documentElement.scrollWidth,
                svgWidth: rect ? rect.width : 0,
                svgHeight: rect ? rect.height : 0
              };
            })()
            """)
        let padMetrics = try XCTUnwrap(rawPadMetrics as? [String: Any])
        let padSVGWidth = (padMetrics["svgWidth"] as? NSNumber)?.doubleValue ?? 0
        let padSVGHeight = (padMetrics["svgHeight"] as? NSNumber)?.doubleValue ?? 0
        let padInnerWidth = (padMetrics["innerWidth"] as? NSNumber)?.doubleValue ?? 0
        let padScrollWidth = (padMetrics["scrollWidth"] as? NSNumber)?.doubleValue ?? 0
        XCTAssertGreaterThan(padSVGWidth, 600)
        XCTAssertLessThanOrEqual(padScrollWidth, padInnerWidth + 1)
        XCTAssertEqual(padSVGHeight, padSVGWidth * (360.0 / 760.0), accuracy: 3.0)
        XCTAssertEqual(Double(padWeb.bounds.height), ceil(padSVGHeight), accuracy: 4.0)
    }

    func testFenceParsingSupportsTildeBacktickLengthsAndPreservesOrdinaryCodeBlocks() async throws {
        let sample = """
        Inline ```not-a-fence``` stays prose.

        ~~~jaz-artifact Tilde with backticks
        <div>```keep```</div>
        ~~~

        ````jaz-artifact
        <svg viewBox="0 0 120 40"><text>```nested```</text></svg>
        ````

        ~~~svg
        <svg viewBox="0 0 10 10"><rect width="10" height="10"/></svg>
        ~~~

        ```html
        <p>Plain HTML source</p>
        ```

        ~~~swift
        let note = "[^1]"
        ~~~
        [^1]: Real footnote
        """

        let blocks = MarkdownBlockParser.parse(sample)
        let codeBlocks: [(String?, String)] = blocks.compactMap { block in
            if case let .code(language, value) = block.kind {
                return (language, value)
            }
            return nil
        }
        XCTAssertEqual(codeBlocks.count, 5)
        XCTAssertEqual(codeBlocks[0].0, "jaz-artifact Tilde with backticks")
        XCTAssertEqual(codeBlocks[0].1, "<div>```keep```</div>")
        XCTAssertEqual(codeBlocks[1].0, "jaz-artifact")
        XCTAssertEqual(codeBlocks[1].1, "<svg viewBox=\"0 0 120 40\"><text>```nested```</text></svg>")
        XCTAssertEqual(codeBlocks[2].0, "svg")
        XCTAssertEqual(codeBlocks[3].0, "html")
        XCTAssertEqual(codeBlocks[4].0, "swift")
        XCTAssertEqual(codeBlocks[4].1, "let note = \"[^1]\"")

        let untitled = try XCTUnwrap(DocumentFileResolver.artifact(language: "jaz-artifact", code: "<svg/>"))
        XCTAssertEqual(untitled.title, "Interactive widget")
        XCTAssertEqual(untitled.artifactType, "svg")
        XCTAssertNil(DocumentFileResolver.artifact(language: "html", code: "<p>hi</p>"))
        XCTAssertNil(DocumentFileResolver.artifact(language: "svg", code: "<svg/>"))
        XCTAssertNil(DocumentFileResolver.artifact(language: "jaz-artifact Empty", code: "   \n  "))

        // Streaming buffer must not split inside a tilde fence, and splits cleanly once closed (including CRLF).
        var buffer = MarkdownStreamingBuffer()
        buffer.append("~~~jaz-artifact Demo\n<svg>\n\n<rect/>")
        XCTAssertTrue(buffer.chunks.isEmpty)
        buffer.append("\n</svg>\n~~~\nNext")
        XCTAssertEqual(buffer.chunks.count, 1)
        XCTAssertTrue(buffer.chunks[0].hasPrefix("~~~jaz-artifact Demo"))
        XCTAssertEqual(buffer.tail, "Next")
        var crlfStream = MarkdownStreamingBuffer()
        crlfStream.append("~~~jaz-artifact CRLF\r\n<svg/>\r\n~~~\r\nTail")
        XCTAssertEqual(crlfStream.chunks.count, 1)
        XCTAssertEqual(crlfStream.tail, "Tail")

        // Indented fences and CRLF line endings strip opening indent and close cleanly.
        let indentedBlocks = MarkdownBlockParser.parse("  ~~~jaz-artifact Indented\r\n  <svg viewBox=\"0 0 80 40\"><rect/></svg>\r\n  ~~~\r\nAfter")
        XCTAssertEqual(indentedBlocks.count, 2)
        if case let .code(language, body) = indentedBlocks[0].kind {
            XCTAssertEqual(language, "jaz-artifact Indented")
            XCTAssertEqual(body, "<svg viewBox=\"0 0 80 40\"><rect/></svg>")
        } else {
            XCTFail("Expected indented tilde fence to parse as code block")
        }
        XCTAssertEqual(indentedBlocks[1].kind, .prose("After"))

        // Artifact link resolution allows relative files and safe schemes, blocking javascript:/data:.
        XCTAssertEqual(
            DocumentFileResolver.artifactLink("chapter.md", relativeTo: "/workspace/docs/design.md"),
            .file(FileReference(path: "/workspace/docs/chapter.md"))
        )
        XCTAssertEqual(
            DocumentFileResolver.artifactLink("https://jaz.chat/docs", relativeTo: "/workspace/docs/design.md"),
            .web(try XCTUnwrap(URL(string: "https://jaz.chat/docs")))
        )
        XCTAssertNil(DocumentFileResolver.artifactLink("javascript:alert(1)", relativeTo: "/workspace/docs/design.md"))
        XCTAssertNil(DocumentFileResolver.artifactLink("data:text/html,<script>alert(1)</script>", relativeTo: "/workspace/docs/design.md"))

        // Host CSP must be injected BEFORE any comment decoy or early script in full HTML documents.
        let hostileHTML = "<!doctype html><html><!-- <head> --><script>window.__early=true</script><body><p id=\"live-html\">Rendered HTML artifact</p></body></html>"
        let wrappedHostile = ArtifactDocumentBuilder.document(for: hostileHTML, colorScheme: .light)
        let cspRange = try XCTUnwrap(wrappedHostile.range(of: "Content-Security-Policy"))
        let commentRange = try XCTUnwrap(wrappedHostile.range(of: "<!-- <head> -->"))
        XCTAssertLessThan(cspRange.lowerBound, commentRange.lowerBound, "Host CSP must precede comment decoys and early scripts")

        // In DocumentReaderView, ordinary html/svg blocks remain source code while jaz-artifact renders in WKWebView.
        content = """
        # Mixed blocks

        ```html
        <div id="plain-html">Plain HTML source</div>
        ```

        ~~~svg
        <svg viewBox="0 0 40 20"><text>Plain SVG source</text></svg>
        ~~~

        ~~~jaz-artifact Full HTML Widget
        \(hostileHTML)
        ~~~
        """

        try show(reference: FileReference(path: "/workspace/mixed.md", line: nil))
        let mounted = await layoutSettles(window!, within: .seconds(8)) {
            self.window?.descendants(of: WKWebView.self).count == 1
        }
        XCTAssertTrue(mounted)
        let webViews = window!.descendants(of: WKWebView.self)
        XCTAssertEqual(webViews.count, 1, "Only jaz-artifact blocks should spawn a WKWebView; html and svg fences must stay source code")

        let web = try XCTUnwrap(webViews.first)
        let ready = await layoutSettles(window!, within: .seconds(8)) { !web.isLoading }
        XCTAssertTrue(ready)

        let renderedText = try await web.evaluateJavaScript("document.getElementById('live-html')?.textContent") as? String
        XCTAssertEqual(renderedText, "Rendered HTML artifact")
        let csp = try await web.evaluateJavaScript("document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]')?.content") as? String
        XCTAssertTrue(csp?.contains("default-src 'none'") == true, "Host CSP must always be injected even when author HTML puts <head> inside a comment")
        let viewport = try await web.evaluateJavaScript("document.querySelector('meta[name=\"viewport\"]')?.content") as? String
        XCTAssertTrue(viewport?.contains("width=device-width") == true)

        // Sandboxed navigation must block both external and self-origin navigation attempts after initial load.
        _ = try? await web.evaluateJavaScript("window.location.href = 'https://example.com/'; 0")
        _ = try? await web.evaluateJavaScript("window.location.href = window.location.href; 0")
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertNotEqual(web.url?.host, "example.com")
        let stillAlive = try await web.evaluateJavaScript("document.getElementById('live-html')?.textContent") as? String
        XCTAssertEqual(stillAlive, "Rendered HTML artifact")
    }

    func testChatMarkdownAndDocumentCardPreviewDoNotRunEmbeddedArtifactWebViews() async throws {
        let tildeArtifact = """
        ~~~jaz-artifact Chat example
        <svg viewBox="0 0 100 40"><text>Chat source</text></svg>
        ~~~
        """
        try showMessage(tildeArtifact) { _ in }
        try? await Task.sleep(for: .milliseconds(200))
        let chatScreen = try recognizedText(in: try XCTUnwrap(window))
        XCTAssertTrue(chatScreen.contains("Chat source"), chatScreen)
        XCTAssertFalse(chatScreen.contains("~~~jaz-artifact"), chatScreen)
        XCTAssertTrue(window!.descendants(of: WKWebView.self).isEmpty)

        // Document card preview in chat must not spawn a WKWebView even for a tilde jaz-artifact document.
        window?.isHidden = true
        window?.rootViewController = nil
        content = "# Architecture\n\n~~~jaz-artifact Diagram\n<svg viewBox=\"0 0 100 40\"><text>Hidden</text></svg>\n~~~"
        try showMessage("[Architecture](docs/architecture.md)") { _ in }
        let cardLoaded = await settle { self.visibleText.contains("Architecture") }
        XCTAssertTrue(cardLoaded)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(window!.descendants(of: WKWebView.self).isEmpty)
    }

    private func waitForDarkBlueFill(in web: WKWebView) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let fill = try? await web.evaluateJavaScript("getComputedStyle(document.querySelector('.c-blue > rect')).fill") as? String,
               fill == "rgb(12, 68, 124)" {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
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


}
