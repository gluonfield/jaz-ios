import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class InlineImageLoadingTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var store: TranscriptImageStore!
    private var window: UIWindow?
    private var defaultsSuiteName = ""

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        store = TranscriptImageStore(
            publicWebImage: PublicWebImageRequest(session: transport, hostCheck: { $0 == "cdn.thirdparty.invalid" })
        )
        defaultsSuiteName = "InlineImageLoadingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        StubBackendURLProtocol.handler = { _ in (200, Data("{\"ok\":true}".utf8)) }
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).inlineimg.invalid/#/connect?key=test-token")
        XCTAssertNil(error)
        StubBackendURLProtocol.handler = nil
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
        UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
    }

    func testImagesBetweenWordsPreserveCaptionsAndSkipLiteralExamples() {
        let line = #"Before ![One](plots/a (2).png) and ![Two](<plots/b c.jpg> "Title") after."#
        XCTAssertEqual(MarkdownBlockParser.parse(line).map(\.kind), [
            .prose("Before"), .image(alt: "One", source: "plots/a (2).png", title: nil),
            .prose("and"), .image(alt: "Two", source: "plots/b c.jpg", title: "Title"), .prose("after.")
        ])
        let code = #"``![Example](one.png)`` and \![Example](two.png)"#
        XCTAssertEqual(MarkdownBlockParser.parse(code).map(\.kind), [.prose(code)])
    }

    func testImageParsingSharesLinkBoundariesWithFileDetection() {
        let code = #"``example ` ![literal](/tmp/a.png)``"#
        let link = #"[file](/tmp/a(2).png)"#
        let text = code + " " + link + #" ![a\]b](<plots/a (2).png>)"#
        XCTAssertEqual(FileReferenceParser.markdownLinkifyFileReferences(in: text), text)
        XCTAssertEqual(MarkdownBlockParser.parse(text).map(\.kind), [
            .prose(code + " " + link), .image(alt: #"a\]b"#, source: "plots/a (2).png", title: nil)
        ])
        XCTAssertEqual(MarkdownBlockParser.parse("A stray ` then ![](plot.jpg)").last?.kind,
                       .image(alt: "", source: "plot.jpg", title: nil))
    }

    func testTapBackendMarkdownImageReusesAuthenticatedBytesInViewer() async throws {
        defer { AccessibilityAutomation.restore() }
        let png = makePNG(color: .orange, size: CGSize(width: 320, height: 180))
        let path = "/v1/sessions/s1/file?path=plots%2Fa%20%2B%20b.png&raw=1"
        var requests: [URLRequest] = []
        StubBackendURLProtocol.handler = { request in
            requests.append(request)
            guard request.url?.absoluteString == self.connection.baseURL + path else { return (404, Data()) }
            return (200, png)
        }
        let view = MarkdownText(text: "Here is ![Chart](/v1/sessions/s1/file?path=plots%2Fa%20%2B%20b.png) in context.")
            .environment(\.transcriptSessionID, "s1")
            .environment(connection)
            .environment(SkillCatalogStore(connection: connection))
        let shown = try showInWindow(view)
        window = shown.window
        defer { TranscriptImageStore.shared.reset() }
        let frame = await shown.window.accessibilityFrame(of: "Open image, Chart", within: .seconds(2))
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let rect = shown.window.convert(try XCTUnwrap(frame), from: nil)
        let tapped = await SyntheticFinger.tap(CGPoint(x: rect.midX, y: rect.midY), in: shown.window)
        XCTAssertTrue(tapped)
        let opened = await layoutSettles(shown.window) {
            shown.window.descendants(of: ZoomingImageView.self).contains { $0.contentSize.width > 0 }
        }
        XCTAssertTrue(opened)
        XCTAssertEqual(requests.count, 1)
    }

    func testProjectedRelativeURLLoadsAsBackendResourceAndNeverAsAFileName() async throws {
        let path = "/v1/sessions/s1/attachments/image-1"
        let png = makePNG(color: .red, size: CGSize(width: 140, height: 110))
        var requests: [URLRequest] = []
        StubBackendURLProtocol.handler = { request in
            requests.append(request)
            return (200, png)
        }
        let projected = try JSONDecoder().decode(ProjectedImage.self, from: Data(#"{"url":"/v1/sessions/s1/attachments/image-1","media_type":"image/png"}"#.utf8))
        let source = try XCTUnwrap(projected.transcriptImageSource(sessionID: "s1"))
        let image = await store.image(for: source, tier: .thumbnail, repository: connection.repository)
        XCTAssertNotNil(image)
        XCTAssertEqual(requests.first?.url?.absoluteString, connection.baseURL + path)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        for path in ["/v1/auth/me", "/v1/sessions/s1/%2e%2e/private", "/v1/sessions/s1/transcript"] {
            if let source = ProjectedImage(url: path).transcriptImageSource(sessionID: "s1") {
                let denied = await store.image(for: source, tier: .inline, repository: connection.repository)
                XCTAssertNil(denied)
            }
        }
        XCTAssertEqual(requests.count, 1)
    }

    func testRelativeFileRefreshPreservesEncodedPathAndReplacesMetadataFlag() async throws {
        let projected = ProjectedImage(path: "v1/sessions/s1/file?raw=0&path=a%2Bb%23c%3F.png#preview")
        let source = try XCTUnwrap(projected.transcriptImageSource(sessionID: "s1"))
        let png = makePNG(color: .blue, size: CGSize(width: 40, height: 20))
        var requests: [URLRequest] = []
        StubBackendURLProtocol.handler = { request in
            requests.append(request)
            return (200, png)
        }
        for tier in [TranscriptImageTier.inline, .full] {
            let image = await store.image(for: source, tier: tier, repository: connection.repository)
            XCTAssertNotNil(image)
        }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.url?.absoluteString, connection.baseURL + "/v1/sessions/s1/file?path=a%2Bb%23c%3F.png&raw=1")
        store.forgetSessionFiles(sessionID: "s1")
        XCTAssertNil(store.cachedImage(for: source, tier: .full))
        let refreshed = await store.image(for: source, tier: .inline, repository: connection.repository)
        XCTAssertNotNil(refreshed)
        XCTAssertEqual(requests.count, 2)
    }

    func testProjectedFileURLAndPlainPathDecodeExactlyOnce() async throws {
        let png = makePNG(color: .blue, size: CGSize(width: 40, height: 20))
        var paths: [String] = []
        StubBackendURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            paths.append(try XCTUnwrap(items?.first { $0.name == "path" }?.value))
            return (200, png)
        }
        let file = ProjectedImage(url: "file:///workspace/plot%20%2520.png")
        let raw = ProjectedImage(path: "/workspace/plot %20.png")
        for projected in [file, raw] {
            let source = try XCTUnwrap(projected.transcriptImageSource(sessionID: "s1"))
            let image = await store.image(for: source, tier: .full, repository: connection.repository)
            XCTAssertNotNil(image)
        }
        XCTAssertEqual(paths, ["/workspace/plot %20.png"])
    }

    func testLoadingStateRendersNativeProgressIndicatorAndTransitionsToImage() async throws {
        let png = makePNG(color: .systemTeal, size: CGSize(width: 240, height: 160))
        var releaseGate: CheckedContinuation<Void, Never>?
        var requestArrived = false

        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/sessions/s1/file" {
                requestArrived = true
                await withCheckedContinuation { continuation in
                    releaseGate = continuation
                }
                return (200, png)
            }
            return (200, Data("{}".utf8))
        }

        let source = TranscriptImageSource.sessionFile(sessionID: "s1", path: "/workspace/chart.png")
        let shown = try showInWindow(
            MarkdownImageBlock(
                alt: "Chart",
                source: "/workspace/chart.png",
                title: nil,
                fontSize: 16,
                findHighlight: nil,
                imageStore: store,
                onOpenFileReference: { _ in },
                onOpenWebURL: { _ in }
            )
            .environment(\.transcriptSessionID, "s1")
            .environment(connection)
            .environment(SkillCatalogStore(connection: connection)),
            size: CGSize(width: 380, height: 420)
        )
        window = shown.window

        let spinnerVisible = await layoutSettles(shown.window) {
            requestArrived && !shown.window.descendants(of: UIActivityIndicatorView.self).isEmpty
        }
        XCTAssertTrue(spinnerVisible, "Loading placeholder must display a native animated ProgressView spinner")

        releaseGate?.resume()
        releaseGate = nil

        let loaded = await layoutSettles(shown.window) {
            self.store.cachedImage(for: source, tier: .inline) != nil &&
                shown.window.descendants(of: UIActivityIndicatorView.self).isEmpty
        }
        XCTAssertTrue(loaded, "Loaded image must replace the loading spinner and populate the cache")
    }

    func testFailureExposesTapToRetryAndRecoversOnRetry() async throws {
        let png = makePNG(color: .systemIndigo, size: CGSize(width: 200, height: 120))
        var attempts = 0
        var capturedPhase: TranscriptImagePhase = .loading
        var capturedRetry: (() -> Void)?

        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/sessions/s-retry/file" else {
                return (200, Data("{}".utf8))
            }
            attempts += 1
            if attempts == 1 {
                return (503, Data(#"{"error":"temporary outage"}"#.utf8))
            }
            return (200, png)
        }

        let source = TranscriptImageSource.sessionFile(sessionID: "s-retry", path: "/workspace/plot.png")
        let shown = try showInWindow(
            TranscriptImageLoader(source: source, tier: .inline, store: store) { phase, retry in
                let _ = {
                    capturedPhase = phase
                    capturedRetry = retry
                }()
                switch phase {
                case .loading:
                    ProgressView()
                case .loaded(let image):
                    Image(uiImage: image).resizable().scaledToFit()
                case .failed:
                    Button("Retry", action: retry)
                }
            }
            .environment(connection),
            size: CGSize(width: 360, height: 240)
        )
        window = shown.window

        let failed = await layoutSettles(shown.window) {
            attempts == 1 && capturedPhase == .failed && capturedRetry != nil
        }
        XCTAssertTrue(failed, "Initial 503 response must transition TranscriptImageLoader to .failed")

        capturedRetry?()

        let recovered = await layoutSettles(shown.window) {
            if case .loaded = capturedPhase {
                return attempts == 2 && self.store.cachedImage(for: source, tier: .inline) != nil
            }
            return false
        }
        XCTAssertTrue(recovered, "Invoking retry must re-fetch and render the image")
    }

    func testMultipleConcurrentInlineImagesLoadInParallelAndSurviveViewRecreation() async throws {
        let png = makePNG(color: .systemGreen, size: CGSize(width: 180, height: 120))
        let paths = (1...4).map { "/workspace/img-\($0).png" }
        var requestsByPath: [String: Int] = [:]
        var gates: [String: CheckedContinuation<Void, Never>] = [:]

        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/sessions/s-multi/file" else {
                return (200, Data("{}".utf8))
            }
            let path = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value ?? ""
            requestsByPath[path, default: 0] += 1
            await withCheckedContinuation { continuation in
                gates[path] = continuation
            }
            return (200, png)
        }

        let markdown = paths.enumerated().map { idx, path in
            "![Image \(idx + 1)](\(path))"
        }.joined(separator: "\n\n")

        let imageStore = try XCTUnwrap(self.store)
        let shown = try showInWindow(
            VStack(alignment: .leading, spacing: 8) {
                ForEach(paths, id: \.self) { path in
                    MarkdownImageBlock(
                        alt: path,
                        source: path,
                        title: nil,
                        fontSize: 16,
                        findHighlight: nil,
                        imageStore: imageStore,
                        onOpenFileReference: { _ in },
                        onOpenWebURL: { _ in }
                    )
                }
            }
            .environment(\.transcriptSessionID, "s-multi")
            .environment(connection)
            .environment(SkillCatalogStore(connection: connection)),
            size: CGSize(width: 390, height: 840)
        )
        window = shown.window

        // All 4 requests must be in flight concurrently (barrier only releases once all 4 arrive).
        let allInFlight = await layoutSettles(shown.window) {
            gates.count == paths.count
        }
        XCTAssertTrue(allInFlight, "All 4 inline images must issue HTTP requests concurrently, not serially: \(gates.keys)")
        XCTAssertEqual(MarkdownBlockParser.parse(markdown).count, 4)

        // Simulate SwiftUI tearing down and recreating the views while requests are still in flight.
        shown.window.isHidden = true
        shown.window.rootViewController = nil
        let recreated = try showInWindow(
            VStack(alignment: .leading, spacing: 8) {
                ForEach(paths, id: \.self) { path in
                    MarkdownImageBlock(
                        alt: path,
                        source: path,
                        title: nil,
                        fontSize: 16,
                        findHighlight: nil,
                        imageStore: imageStore,
                        onOpenFileReference: { _ in },
                        onOpenWebURL: { _ in }
                    )
                }
            }
            .environment(\.transcriptSessionID, "s-multi")
            .environment(connection)
            .environment(SkillCatalogStore(connection: connection)),
            size: CGSize(width: 390, height: 840)
        )
        window = recreated.window

        try? await Task.sleep(for: .milliseconds(80))
        // Release all 4 original requests.
        let openGates = gates.values
        gates.removeAll()
        for gate in openGates {
            gate.resume()
        }

        let allCached = await layoutSettles(recreated.window) {
            paths.allSatisfy { path in
                self.store.cachedImage(for: .sessionFile(sessionID: "s-multi", path: path), tier: .inline) != nil
            }
        }
        XCTAssertTrue(allCached, "Recreated views must receive images from the original in-flight loads")
        for path in paths {
            XCTAssertEqual(requestsByPath[path], 1, "View recreation must coalesce onto in-flight load without restarting \(path)")
        }
    }

    func testColdCloudAttachmentTapUsesImmutableUploadWithoutHistoryLookup() async throws {
        defer {
            AccessibilityAutomation.restore()
            TranscriptImageStore.shared.reset()
        }
        // turnUploadAttachments supplies these fields for both saved blocks and room events.
        let row = try JSONDecoder().decode(MessageBlock.self, from: Data(#"""
        {"type":"attachment","id":"input_17","name":"plot #2.png","mime_type":"image/png",
         "uri":"/v1/runs/run_17/files/uploads/plot%20%232.png"}
        """#.utf8))
        let png = makePNG(color: .orange, size: CGSize(width: 320, height: 180))
        let client = APIClient(baseURL: connection.baseURL, token: "cloud-token", session: transport)
        connection.mode = .cloud
        connection.repository = CloudSessionRepository(
            client: client, initialTicket: AuthResourceTicket(token: "valid", expiresAt: "2099-01-01T00:00:00Z")
        )
        var requests: [URLRequest] = []
        StubBackendURLProtocol.handler = { request in
            requests.append(request)
            let url = try XCTUnwrap(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(url.path, "/v1/runs/run_17/files/uploads/plot #2.png")
            XCTAssertEqual(items?.first { $0.name == "input_id" }?.value, "input_17")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-token")
            return (200, png)
        }
        let item = MessageAttachmentItem(block: row)
        let shown = try showInWindow(
            UserMessageView(text: "", attachments: [item], sessionID: "room").environment(connection)
        )
        window = shown.window
        let ready = await layoutSettles(shown.window) {
            TranscriptImageStore.shared.cachedImage(for: item.imageSource(sessionID: "room"), tier: .thumbnail) != nil
        }
        XCTAssertTrue(ready)
        let tapped = await shown.window.activate("Image, plot #2.png")
        XCTAssertTrue(tapped)
        let opened = await layoutSettles(shown.window) {
            shown.window.descendants(of: ZoomingImageView.self).contains { $0.contentSize.width > 0 }
        }
        XCTAssertTrue(opened)
        XCTAssertEqual(requests.count, 1)
    }

    func testViewerWaitsForConnectionWhenOpeningCachedTranscript() async throws {
        let repository = try XCTUnwrap(connection.repository)
        connection.repository = nil
        connection.status = .checking
        let item = TranscriptViewerImage(source: .sessionFile(sessionID: "s1", path: "plot.png"), name: "Plot")
        let png = makePNG(color: .blue, size: CGSize(width: 320, height: 180))
        StubBackendURLProtocol.handler = { _ in (200, png) }
        let shown = try showInWindow(
            TranscriptImageViewer(images: [item], selection: item.id, store: store).environment(connection)
        )
        window = shown.window
        let waiting = await layoutSettles(shown.window, within: .seconds(1)) {
            !shown.window.descendants(of: UIActivityIndicatorView.self).isEmpty
        }
        XCTAssertTrue(waiting)
        connection.repository = repository
        connection.status = .connected
        let opened = await layoutSettles(shown.window) {
            shown.window.descendants(of: ZoomingImageView.self).contains { $0.contentSize.width > 0 }
        }
        XCTAssertTrue(opened)
    }

    func testCloudMultipleConcurrentImagesCoalesceRunIDAndResourceTicketRefreshes() async throws {
        let png = makePNG(color: .systemOrange, size: CGSize(width: 160, height: 100))
        let baseURL = "https://\(UUID().uuidString.lowercased()).cloudimg.invalid"
        var threadDetailCalls = 0
        var authMeCalls = 0
        var activeTicket = "tkt_v1"

        StubBackendURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/v1/threads/thr_img":
                threadDetailCalls += 1
                try? await Task.sleep(for: .milliseconds(30))
                return (200, Data(#"{"id":"thr_img","run_id":"run_img","title":"Images","status":"idle","updated_at":"2026-11-26T00:00:00Z"}"#.utf8))
            case "/v1/auth/me":
                authMeCalls += 1
                try? await Task.sleep(for: .milliseconds(30))
                let ticket = activeTicket
                return (200, Data(#"{"user_id":"u1","org_id":"o1","role":"member","resource_ticket":{"token":"\#(ticket)","expires_at":"2099-01-01T00:00:00Z"}}"#.utf8))
            default:
                if url.path.hasPrefix("/v1/runs/run_img/files/") {
                    let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "ticket" })?.value
                    if ticket != activeTicket {
                        return (401, Data(#"{"error":"expired"}"#.utf8))
                    }
                    return (200, png)
                }
                return (404, Data("{}".utf8))
            }
        }

        let repo = CloudSessionRepository(
            client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: transport),
            initialTicket: nil
        )

        // Cold launch: 5 concurrent images with no cached runID and no cached resource ticket.
        let batch1 = (1...5).map { "/workspace/cold-\($0).png" }
        let results1 = await withTaskGroup(of: UIImage?.self, returning: [UIImage?].self) { group in
            for path in batch1 {
                group.addTask { @MainActor in
                    await self.store.image(
                        for: .sessionFile(sessionID: "thr_img", path: path),
                        tier: .inline,
                        repository: repo
                    )
                }
            }
            var images: [UIImage?] = []
            for await img in group {
                images.append(img)
            }
            return images
        }

        XCTAssertEqual(results1.compactMap { $0 }.count, 5, "All 5 cold-launch Cloud images must load")
        XCTAssertEqual(threadDetailCalls, 1, "5 concurrent images must coalesce into 1 /v1/threads/{id} call")
        XCTAssertEqual(authMeCalls, 1, "5 concurrent images must coalesce into 1 /v1/auth/me ticket fetch")

        // Now rotate the server ticket so all 5 concurrent images hit 401 simultaneously.
        activeTicket = "tkt_v2"
        let batch2 = (1...5).map { "/workspace/rotated-\($0).png" }
        let results2 = await withTaskGroup(of: UIImage?.self, returning: [UIImage?].self) { group in
            for path in batch2 {
                group.addTask { @MainActor in
                    await self.store.image(
                        for: .sessionFile(sessionID: "thr_img", path: path),
                        tier: .inline,
                        repository: repo
                    )
                }
            }
            var images: [UIImage?] = []
            for await img in group {
                images.append(img)
            }
            return images
        }

        XCTAssertEqual(results2.compactMap { $0 }.count, 5, "All 5 post-401 Cloud images must recover")
        XCTAssertEqual(threadDetailCalls, 1, "Cached runID must not be re-fetched")
        XCTAssertEqual(authMeCalls, 2, "5 simultaneous 401s must coalesce into 1 single /v1/auth/me refresh")
    }

    func testWebImageAuthenticatesSameOriginAndStripsAuthForThirdPartyAndDecodesDataURI() async throws {
        let png = makePNG(color: .systemPurple, size: CGSize(width: 140, height: 90))
        var sameOriginAuth: String?
        var thirdPartyAuth: String?
        var thirdPartyCookiesAllowed: Bool?

        let sameOriginURL = try XCTUnwrap(URL(string: "\(connection.baseURL)/v1/sessions/s1/file?path=inline.png&raw=1"))
        let thirdPartyURL = try XCTUnwrap(URL(string: "https://cdn.thirdparty.invalid/assets/photo.png"))
        let nonImageEndpoint = try XCTUnwrap(URL(string: "\(connection.baseURL)/v1/auth/me"))

        StubBackendURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            if url == sameOriginURL {
                sameOriginAuth = request.value(forHTTPHeaderField: "Authorization")
                return (200, png)
            }
            if url == thirdPartyURL {
                thirdPartyAuth = request.value(forHTTPHeaderField: "Authorization")
                thirdPartyCookiesAllowed = request.httpShouldHandleCookies
                return (200, png)
            }
            if url == nonImageEndpoint {
                XCTFail("Transcript images cannot call unrelated backend endpoints")
            }
            return (404, Data())
        }

        let sameOriginImage = await store.image(
            for: .webImage(sameOriginURL),
            tier: .inline,
            repository: connection.repository
        )
        XCTAssertNotNil(sameOriginImage)
        XCTAssertEqual(sameOriginAuth, "Bearer test-token", "Same-origin web images must authenticate with Bearer token")

        let nonImage = await store.image(for: .webImage(nonImageEndpoint), tier: .inline, repository: connection.repository)
        XCTAssertNil(nonImage)

        let thirdPartyImage = await store.image(
            for: .webImage(thirdPartyURL),
            tier: .inline,
            repository: connection.repository
        )
        XCTAssertNotNil(thirdPartyImage)
        XCTAssertNil(thirdPartyAuth, "Third-party web images must never receive Jaz Bearer credentials")
        XCTAssertEqual(thirdPartyCookiesAllowed, false, "Third-party web images must not send app cookies")

        let dataURI = "data:image/png;base64,\(png.base64EncodedString())"
        let inlineDataImage = await store.image(
            for: .dataURI(dataURI),
            tier: .inline,
            repository: nil
        )
        XCTAssertNotNil(inlineDataImage, "Raster data:image/... URIs must decode without network")
    }

    func testProjectedSVGDataURIUsesTheImageDecoderWithoutALinkOrConnection() async throws {
        let markup = #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20"/></svg>"#
        let image = ProjectedImage(url: "data:image/svg+xml;base64," + Data(markup.utf8).base64EncodedString())
        XCTAssertEqual(image.displayName, "Image")
        let source = try XCTUnwrap(image.transcriptImageSource(sessionID: nil))
        let decoded = await store.image(for: source, tier: .thumbnail, repository: nil)
        let size = try XCTUnwrap(decoded?.size)
        XCTAssertEqual(size.width, 2 * size.height, accuracy: 1)
    }

    func testSVGDetectionRejectsBinaryRasterWithSVGMetadataAndAcceptsValidSVG() {
        let png = makePNG(color: .systemBlue, size: CGSize(width: 60, height: 60))
        var fakePNGWithXMP = png.prefix(32)
        fakePNGWithXMP.append(Data("<xmp><svg xmlns='http://www.w3.org/2000/svg'/></xmp>".utf8))
        fakePNGWithXMP.append(png.dropFirst(32))

        XCTAssertFalse(
            TranscriptImageKind.isSVG(Data(fakePNGWithXMP)),
            "Binary PNG with `<svg` inside metadata must never be misclassified as SVG"
        )
        XCTAssertTrue(
            TranscriptImageKind.isSVG(Data("\u{FEFF}  <?xml version=\"1.0\"?>\n<svg viewBox=\"0 0 10 10\"></svg>".utf8))
        )
        XCTAssertFalse(TranscriptImageKind.isSVG(Data("plain text mentioning <svg> tag".utf8)))
    }

    func testForgetSessionFilesEvictsCacheAndPreventsStaleInFlightWriteBack() async throws {
        let oldPNG = makePNG(color: .systemRed, size: CGSize(width: 80, height: 80))
        let newPNG = makePNG(color: .systemGreen, size: CGSize(width: 120, height: 80))
        var callCount = 0
        var firstGate: CheckedContinuation<Void, Never>?

        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/sessions/s-forget/file" else {
                return (200, Data("{}".utf8))
            }
            callCount += 1
            if callCount == 1 {
                await withCheckedContinuation { firstGate = $0 }
                return (200, oldPNG)
            }
            return (200, newPNG)
        }

        let source = TranscriptImageSource.sessionFile(sessionID: "s-forget", path: "/workspace/live.png")

        let staleLoad = Task { @MainActor in
            await self.store.image(for: source, tier: .inline, repository: self.connection.repository)
        }
        let started = await waitUntil { firstGate != nil }
        XCTAssertTrue(started)

        store.forgetSessionFiles(sessionID: "s-forget")

        // Finish the old request after invalidation: it must not write stale bytes back into the cache.
        firstGate?.resume()
        firstGate = nil
        _ = await staleLoad.value
        XCTAssertNil(store.cachedImage(for: source, tier: .inline), "Stale in-flight response must not repopulate cache after forgetSessionFiles")

        let fresh = await store.image(for: source, tier: .inline, repository: connection.repository)
        XCTAssertNotNil(fresh)
        XCTAssertEqual(callCount, 2)
    }

    func testCancelledCallerDoesNotAbortSharedInFlightLoadAndCorruptBytesDoNotStick() async throws {
        let validPNG = makePNG(color: .systemMint, size: CGSize(width: 100, height: 80))
        var gate: CheckedContinuation<Void, Never>?
        var requestCount = 0

        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/sessions/s-shared/file" else {
                return (200, Data("{}".utf8))
            }
            requestCount += 1
            if requestCount == 1 {
                await withCheckedContinuation { gate = $0 }
                return (200, validPNG)
            }
            if requestCount == 2 {
                // Corrupt 200 payload (HTML error page instead of image bytes).
                return (200, Data("<html>bad gateway</html>".utf8))
            }
            return (200, validPNG)
        }

        let sharedSource = TranscriptImageSource.sessionFile(sessionID: "s-shared", path: "/workspace/shared.png")
        let cancelledCaller = Task { @MainActor in
            await self.store.image(for: sharedSource, tier: .inline, repository: self.connection.repository)
        }
        let started = await waitUntil { gate != nil }
        XCTAssertTrue(started)

        let survivingCaller = Task { @MainActor in
            await self.store.image(for: sharedSource, tier: .inline, repository: self.connection.repository)
        }
        // Cancelling the first waiter must not cancel the shared in-flight request for the second waiter.
        cancelledCaller.cancel()
        gate?.resume()
        gate = nil

        let survivingImage = await survivingCaller.value
        XCTAssertNotNil(survivingImage, "Cancelling one waiter must not abort a shared in-flight image load")
        XCTAssertEqual(requestCount, 1)

        // Corrupt 200 bytes must fail cleanly AND be evicted so a subsequent retry fetches fresh bytes.
        let corruptSource = TranscriptImageSource.sessionFile(sessionID: "s-shared", path: "/workspace/corrupt.png")
        let failed = await store.image(for: corruptSource, tier: .inline, repository: connection.repository)
        XCTAssertNil(failed)
        let recovered = await store.image(for: corruptSource, tier: .inline, repository: connection.repository)
        XCTAssertNotNil(recovered, "Undecodable bytes must not stick in cache and block subsequent recovery")
        XCTAssertEqual(requestCount, 3)
    }

    func testSameOriginWebImageRequiresConnectionWhileThirdPartyDoesNot() throws {
        let sameOrigin = try XCTUnwrap(URL(string: "\(connection.baseURL)/v1/sessions/s1/file?path=a.png&raw=1"))
        let thirdParty = try XCTUnwrap(URL(string: "https://cdn.example.invalid/a.png"))

        XCTAssertTrue(TranscriptImageSource.webImage(sameOrigin).requiresConnection(baseURL: connection.baseURL))
        XCTAssertFalse(TranscriptImageSource.webImage(thirdParty).requiresConnection(baseURL: connection.baseURL))
        XCTAssertFalse(TranscriptImageSource.dataURI("data:image/png;base64,AA==").requiresConnection(baseURL: connection.baseURL))
        XCTAssertFalse(TranscriptImageSource.dataURI("data:image/svg+xml,<svg/>").requiresConnection(baseURL: connection.baseURL))
    }

    private func makePNG(color: UIColor, size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ predicate: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
