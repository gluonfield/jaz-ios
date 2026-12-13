import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class BotChatImageTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var window: UIWindow?
    private var stored = true
    private var requests: [URLRequest] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let botID = "image-bot"
    private var path = "/server/runs/solved shapes #1.png"
    private var text = ""
    private var imageData = Data()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        if let fixture = environment["JAZ_BOT_MESSAGE_FIXTURE"], let image = environment["JAZ_BOT_IMAGE_FIXTURE"] {
            text = try String(contentsOfFile: fixture, encoding: .utf8)
            imageData = try Data(contentsOf: URL(fileURLWithPath: image))
            path = try XCTUnwrap(MarkdownBlockParser.parse(text).compactMap { block -> String? in
                if case let .image(_, source, _) = block.kind {
                    return source
                }
                return nil
            }.first)
        } else {
            text = "Here are the shapes.\n\n![Solved shapes](<\(path)>)\n\n[Full size](<\(path)>)"
            imageData = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 120)).pngData { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
                UIColor.black.setFill()
                context.fill(CGRect(x: 30, y: 30, width: 80, height: 60))
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/bots":
                return (200, try JSONSerialization.data(withJSONObject: ["bots": [["id": botID, "name": "Image Bot", "kind": "bot", "avatar": ["shape": "circle", "color": "gray"], "status": "idle", "unread": false, "updated_at": "2026-10-25T05:00:00Z"]]]))
            case "/v1/threads/\(botID)/queue":
                return (200, Data(ThreadWireFixture.queue().utf8))
            case "/v1/sessions/\(botID)/messages":
                return (200, try history())
            case "/v1/sessions/\(botID)/file", "/v1/sessions/\(botID)/attachments/uploaded":
                requests.append(request)
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let filePath = query?.first { $0.name == "path" }?.value ?? ""
                if filePath.hasSuffix(".md") || filePath.hasSuffix(".html") {
                    return (200, try JSONEncoder().encode(SessionFileRead(path: filePath, content: "# Opened document", size: 17)))
                }
                return (200, imageData)
            case "/v1/threads/\(botID)/events":
                await withCheckedContinuation { waiting.append($0) }
                return (200, Data("data: \(try eventJSON())\n\n".utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotChatImageTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).images.invalid/#/connect?key=test-token")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        TranscriptImageStore.shared.forgetSessionFiles(sessionID: botID)
    }

    override func tearDown() async throws {
        for continuation in waiting {
            continuation.resume()
        }
        waiting = []
        streams.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
        TranscriptImageStore.shared.forgetSessionFiles(sessionID: botID)
    }

    func testPersistedBotImageRendersAndReloadsThroughAuthenticatedServerFiles() async throws {
        try await show()
        try await verifyImage(label: "history")
        window?.isHidden = true
        window?.rootViewController = nil
        TranscriptImageStore.shared.forgetSessionFiles(sessionID: botID)
        await sessions.loadThread(id: botID, force: true)
        try await show()
        try await verifyImage(label: "reloaded")
        XCTAssertGreaterThanOrEqual(requests.count, 2)
    }

    func testLiveBotImageUsesTheNativeRenderer() async throws {
        stored = false
        try await show()
        let subscribed = await layoutSettles(window!) { !self.waiting.isEmpty }
        XCTAssertTrue(subscribed)
        stored = true
        let open = waiting
        waiting = []
        for continuation in open {
            continuation.resume()
        }
        try await verifyImage(label: "live")
        XCTAssertTrue(streams.events(for: botID).contains { $0.roomMessage?.text == text })
    }

    func testSharedViewerDecodesAndZoomsServerFilesAndAttachments() async throws {
        for source in [
            TranscriptImageSource.sessionFile(sessionID: botID, path: path),
            .attachment(sessionID: botID, attachmentID: "uploaded"),
        ] {
            let item = TranscriptViewerImage(source: source, name: "Shapes")
            let shown = try showInWindow(
                TranscriptImageViewer(images: [item], selection: item.id).environment(connection),
                size: CGSize(width: 402, height: 874)
            )
            window = shown.window
            let loaded = await layoutSettles(shown.host.view) {
                !shown.window.descendants(of: ZoomingImageView.self).isEmpty
            }
            XCTAssertTrue(loaded)
            let zoom = try XCTUnwrap(shown.window.descendants(of: ZoomingImageView.self).first)
            let image = try XCTUnwrap(zoom.descendants(of: UIImageView.self).first?.image?.cgImage)
            XCTAssertGreaterThan(image.width, 0)
            print("TASK83 native viewer: decoded=\(image.width)x\(image.height) source=\(source.key)")
            zoom.setZoomScale(zoom.maximumZoomScale, animated: false)
            XCTAssertGreaterThan(zoom.zoomScale, zoom.minimumZoomScale)
            XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            try capture(label: source == .sessionFile(sessionID: botID, path: path) ? "viewer-file" : "viewer-attachment")
            shown.window.isHidden = true
            shown.window.rootViewController = nil
        }
    }

    func testSpacedPathsAndFileURLsKeepSurroundingMarkdownInBotAndOrdinaryMessages() async throws {
        path = "/server/runs/solved shapes #1.png"
        for destination in ["<\(path)>", URL(fileURLWithPath: path).absoluteString] {
            text = "Before **strong** and `code`.\n\n![Shapes](\(destination))\n\n- List item\n\n[Full size](<\(path)>)"
            await sessions.loadThread(id: botID, force: true)
            XCTAssertEqual(sessions.details[botID]?.events.last?.roomMessage?.text, text)
            try await show()
            try await verifyImage(label: destination.hasPrefix("<") ? "spaces" : "file-url")
            try verifySurroundingMarkdown()
            window?.isHidden = true
            window?.rootViewController = nil
            TranscriptImageStore.shared.forgetSessionFiles(sessionID: botID)
            let shown = try showInWindow(
                BoundedMarkdownText(text: text)
                    .environment(\.transcriptSessionID, botID)
                    .environment(connection)
                    .environment(SkillCatalogStore(connection: connection)),
                size: CGSize(width: 402, height: 874)
            )
            window = shown.window
            try await verifyImage(label: "ordinary")
            try verifySurroundingMarkdown()
            window?.isHidden = true
            window?.rootViewController = nil
            TranscriptImageStore.shared.forgetSessionFiles(sessionID: botID)
        }
    }

    func testBotFileLinksOpenAuthenticatedReaderForPlainAndStructuredMessages() async throws {
        for (message, expectedPath) in [
            ("Read [the report](reports/notes.md) first.", "reports/notes.md"),
            ("## Result\n\n[HTML result](</server/runs/My report.html>)", "/server/runs/My report.html"),
            ("The output is /server/runs/report.html", "/server/runs/report.html"),
        ] {
            text = message
            await sessions.loadThread(id: botID, force: true)
            requests = []
            try await show()
            var activated = false
            let ready = await layoutSettles(window!) {
                for view in self.window!.descendants(of: UITextView.self) {
                    var link: URL?
                    view.attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: view.attributedText.length)) { value, _, _ in
                        if let url = value as? URL, DocumentFileResolver.reference(from: url, relativeTo: nil) != nil { link = url }
                    }
                    if let link, let delegate = view.delegate as? SelectableText.Coordinator {
                        if !activated { delegate.openURL(link); activated = true }
                        return true
                    }
                }
                return false
            }
            XCTAssertTrue(ready, message)
            let opened = await layoutSettles(window!) { !self.requests.isEmpty }
            XCTAssertTrue(opened, "A bot file tap must reach the server reader: \(message)")
            XCTAssertEqual(requests.last?.url?.path, "/v1/sessions/\(botID)/file")
            let query = URLComponents(url: try XCTUnwrap(requests.last?.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "path" }?.value, expectedPath)
            XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            window?.isHidden = true
            window?.rootViewController = nil
        }
    }

    func testStandaloneBotMarkdownUsesDocumentCard() async throws {
        text = "[Report](reports/notes.md)"
        await sessions.loadThread(id: botID, force: true)
        try await show()
        let preview = await layoutSettles(window!) { !self.requests.isEmpty }
        XCTAssertTrue(preview)
        let request = try XCTUnwrap(requests.last)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, "reports/notes.md")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    private func verifySurroundingMarkdown() throws {
        let texts = try XCTUnwrap(window).descendants(of: UITextView.self).compactMap(\.attributedText)
        let prose = try XCTUnwrap(texts.first { $0.string == "Before strong and code." })
        let boldRange = (prose.string as NSString).range(of: "strong")
        let font = try XCTUnwrap(prose.attribute(.font, at: boldRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(texts.contains { $0.string == "List item" })
        let link = try XCTUnwrap(texts.first { $0.string.contains("Full size") })
        let url = try XCTUnwrap(link.attribute(.link, at: (link.string as NSString).range(of: "Full size").location, effectiveRange: nil) as? URL)
        XCTAssertEqual(FileReferenceParser.reference(from: url)?.path, path)
    }

    private func show() async throws {
        let bots = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
        await bots.refresh()
        XCTAssertNil(bots.error)
        _ = try XCTUnwrap(bots.bot(botID))
        let shown = try showInWindow(
            NavigationStack { BotChatView(botID: botID) }
                .environment(connection)
                .environment(sessions)
                .environment(sessions.uploads)
                .environment(streams)
                .environment(bots)
                .environment(NavigationStore())
                .environment(AppPreferences())
                .environment(WorkspaceFileStore(connection: connection))
                .environment(ThreadContextStore(connection: connection))
                .environment(SkillCatalogStore(connection: connection))
                .preferredColorScheme(.dark),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        let loaded = await layoutSettles(shown.host.view) {
            self.sessions.details[self.botID] != nil
        }
        XCTAssertTrue(loaded, "The real bot route must load before image verification")
        XCTAssertNil(sessions.detailErrors[botID])
        _ = try XCTUnwrap(sessions.details[botID])
    }

    private func verifyImage(label: String) async throws {
        let source = TranscriptImageSource.sessionFile(sessionID: botID, path: path)
        let loaded = await layoutSettles(try XCTUnwrap(window)) {
            TranscriptImageStore.shared.cachedImage(for: source, tier: .inline) != nil
        }
        try capture(label: label)
        XCTAssertTrue(loaded, "The bot bubble must request and decode its inline image")
        let image = try XCTUnwrap(TranscriptImageStore.shared.cachedImage(for: source, tier: .inline))
        let bitmap = try XCTUnwrap(image.cgImage)
        XCTAssertGreaterThan(bitmap.width, 0)
        print("TASK83 native \(label): decoded=\(bitmap.width)x\(bitmap.height) requests=\(requests.count)")
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.url?.host, URL(string: connection.baseURL)?.host)
        let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)).queryItems
        XCTAssertEqual(query?.first { $0.name == "path" }?.value, path)
        XCTAssertEqual(query?.first { $0.name == "raw" }?.value, "1")
    }

    private func capture(label: String) throws {
        let window = try XCTUnwrap(window)
        let capture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let output = ProcessInfo.processInfo.environment["JAZ_BOT_IMAGE_OUTPUT"] {
            try capture.pngData()?.write(to: URL(fileURLWithPath: output).appending(path: "\(label).png"))
        }
    }

    private func eventJSON() throws -> String {
        let event: [String: Any] = ["session_id": botID, "seq": 544, "type": "room_message", "at": "2026-10-25T05:46:36Z", "room_message": ["speaker": "bot", "bot_id": botID, "name": "Image Bot", "text": text]]
        return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: event), encoding: .utf8))
    }

    private func history() throws -> Data {
        let event = try JSONSerialization.jsonObject(with: Data(try eventJSON().utf8))
        return try JSONSerialization.data(withJSONObject: ["session": ["id": botID, "slug": botID, "title": "Image Bot", "runtime": "acp", "source_type": "bot", "status": "idle", "created_at": "2026-10-25T05:00:00Z", "updated_at": "2026-10-25T05:46:36Z", "last_attention_at": "2026-10-25T05:46:36Z"], "messages": [], "events": stored ? [event] : [], "has_earlier": false, "history_revision": 1, "latest_event_seq": stored ? 544 : 0])
    }
}
