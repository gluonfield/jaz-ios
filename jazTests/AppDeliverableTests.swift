import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import jaz

/// What `create_artifact` and Save as artifact deliver: an artifact's card in a thread and
/// in a bot's chat, the approval a draft waits for, and the artifact or
/// document a person saves themselves.
@MainActor
final class AppDeliverableTests: XCTestCase {
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var services: AppServices!
    private var window: UIWindow?
    /// The apps the server lists as saved, in the order they were saved.
    private var saved: [[String: Any]] = []
    private var writes: [(method: String, path: String, body: [String: Any])] = []

    private let botID = "bot-maker"
    private let threadID = "thread-maker"

    private let chart = """
    <svg viewBox="0 0 320 120" xmlns="http://www.w3.org/2000/svg">
      <rect x="20" y="60" width="50" height="50" fill="#185FA5"/>
      <rect x="90" y="35" width="50" height="75" fill="#185FA5"/>
      <rect x="160" y="20" width="50" height="90" fill="#185FA5"/>
      <rect x="230" y="45" width="50" height="65" fill="#185FA5"/>
      <text x="20" y="16" font-family="-apple-system" font-size="12" fill="#666">Workouts each week</text>
    </svg>
    """

    private let page = #"<html data-value="2 > 1"><body><button>Count</button></body></html>"#

    private let notes = """
    # Field notes

    The press line ran its second shift and the scrap rate held steady.

    - Clamp pressure stayed within its band
    - Two short stops, both under a minute
    """

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "AppDeliverableTests.\(UUID().uuidString)"))
        saved = [app(id: "app_tracker", title: "Habit tracker", kind: "artifact", thread: botID, createdAt: "2026-11-29T09:02:00Z")]
        writes = []
        StubBackendURLProtocol.handler = { [unowned self] request in
            try await respond(to: request)
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await services.connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).cards.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        AccessibilityAutomation.restore()
        services.streams.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        services.sessions.reset()
        services.connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    // MARK: - Reading create_artifact

    func testSaveAsAppEncodesStableSourceKeys() throws {
        let document = AppBundleInput.document(markdown: "# Plan", path: "/work/plan.md", sourceThreadID: "thread")
        let artifact = AppBundleInput.artifact(
            ArtifactEvent(title: "Clock", widgetCode: "abc"),
            sourceThreadID: "thread"
        )
        let encode = JSONEncoder()
        let documentBody = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(document)) as? [String: Any])
        let artifactBody = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(artifact)) as? [String: Any])
        XCTAssertEqual(documentBody["source_thread_id"] as? String, "thread")
        XCTAssertEqual(documentBody["source_key"] as? String, "/work/plan.md")
        XCTAssertEqual(artifactBody["source_key"] as? String, "artifact:Clock:96354")
    }

    func testCreateArtifactReadsAsItsArtifactOrItsDraftHoweverAnAgentWrapsTheResult() throws {
        let savedText = #"{"note":"Saved","app_id":"app_1","title":" Habit tracker ","kind":"artifact","version":1}"#
        let direct = call(output: .string(savedText))
        XCTAssertEqual(AppTool.deliverable(for: direct), .saved(id: "app_1", title: "Habit tracker", kind: .artifact))

        let wrapped = call(
            name: "mcp__jaztools__create_artifact",
            output: .object(["content": .array([.object(["type": .string("text"), "text": .string(savedText)])])])
        )
        XCTAssertEqual(AppTool.deliverable(for: wrapped)?.savedAppID, "app_1")

        let deferred = ACPToolCall(
            id: "call-deferred",
            status: "completed",
            toolName: "call_tool",
            rawInput: .object(["name": .string("jaztools.create_artifact")]),
            rawOutput: .object(["structuredContent": .object(["app_id": .string("app_2"), "kind": .string("document")])])
        )
        XCTAssertEqual(AppTool.deliverable(for: deferred), .saved(id: "app_2", title: "Untitled artifact", kind: .document))

        var plugin = deferred
        plugin.toolName = "other.call_tool"
        XCTAssertNil(AppTool.deliverable(for: plugin))
        plugin.title = "create_artifact"
        XCTAssertNil(AppTool.deliverable(for: plugin))

        guard case let .pending(draft)? = AppTool.deliverable(for: call(output: .string(draftText(expires: "2099-01-01T00:00:00Z")))) else {
            return XCTFail("A staged draft waits for approval")
        }
        XCTAssertEqual(draft.draftID, "draft_1")
        XCTAssertEqual(draft.targetAppID, "app_digest")
        XCTAssertEqual(draft.approvals, [.ai, .tools(["gmail.search"]), .desktop], "Its own storage needs no approval")
        XCTAssertFalse(draft.isExpired())
        XCTAssertEqual(AppDeliverable.pending(draft).note(), "Needs approval")

        guard case let .pending(expired)? = AppTool.result(output: .string(draftText(expires: "2020-01-01T00:00:00Z"))) else {
            return XCTFail("An expired draft is still read")
        }
        XCTAssertTrue(expired.isExpired())

        XCTAssertEqual(AppTool.deliverable(for: call(status: "in_progress", output: nil)), .saving)
        XCTAssertNil(AppTool.deliverable(for: call(output: .object(["isError": .bool(true), "app_id": .string("app_1")]))))
        XCTAssertNil(AppTool.deliverable(for: call(status: "failed", output: .string("bundle too large"))))
        XCTAssertEqual(AppTool.deliverable(for: call(name: "publish_app", output: .string(savedText)))?.savedAppID, "app_1", "A transcript saved before the rename still shows its artifact")
        XCTAssertNil(AppTool.deliverable(for: call(name: "show_widget", output: .string(savedText))))
        XCTAssertNil(AppTool.deliverable(for: call(name: "other.create_artifact", output: .string(savedText))))
        XCTAssertNil(AppTool.deliverable(for: call(status: "failed", output: .string(savedText))))
    }

    func testAPublishedAppFollowsItsToolRunAsItsOwnItemAndAFailedOneStaysInIt() throws {
        let publish = call(id: "call-app", output: .string(#"{"app_id":"app_1","title":"Habit tracker","kind":"artifact"}"#))
        let failed = call(id: "call-failed", status: "failed", output: .string("bundle too large"))
        let read = ACPToolCall(id: "call-read", status: "completed", toolName: "Read")
        let timeline = TimelineBuilder.build(
            messages: [ChatMessage(seq: 1, role: "user", content: "Build it", reasoning: nil, blocks: [], createdAt: "2026-11-29T09:00:00Z")],
            events: [
                toolEvent(seq: 2, session: threadID, calls: [read], at: "2026-11-29T09:00:10Z"),
                toolEvent(seq: 3, session: threadID, calls: [failed], at: "2026-11-29T09:00:20Z"),
                toolEvent(seq: 4, session: threadID, calls: [publish], at: "2026-11-29T09:00:30Z"),
                messageEvent(seq: 5, session: threadID, text: "Your tracker is saved.", at: "2026-11-29T09:00:40Z"),
            ],
            sessionID: threadID
        )
        let flow = try XCTUnwrap(timeline.turns.first).items
        guard case let .tools(work, _, _) = flow[0], case let .app(lifted, callID, _) = flow[1] else {
            return XCTFail("\(flow.map(\.id))")
        }
        XCTAssertEqual(work.map(\.id), ["call-read", "call-failed"])
        XCTAssertEqual(lifted, .saved(id: "app_1", title: "Habit tracker", kind: .artifact))
        XCTAssertEqual(callID, "call-app")
        XCTAssertEqual(flow[1].id, "app-call-app")
        let search = TranscriptFindContent(item: flow[1], timeline: timeline, sessionID: threadID)
        XCTAssertEqual(search.count(query: FindQuery("Habit tracker")), 1)

        let folded = TimelineBuilder.classifyTurnItems(flow, timeline: timeline)
        XCTAssertEqual(folded.work.map(\.id), [flow[0].id], "Only the tool run folds under Worked for")
        XCTAssertEqual(folded.result.map(\.id), [flow[1].id, flow[2].id])
    }

    func testRejectionAfterAnInterveningMessageEndsTheSavingCard() throws {
        let read = ACPToolCall(id: "read", status: "completed", toolName: "Read")
        let pending = call(status: "running", output: nil)
        let failed = call(status: "failed", output: .string("rejected"))
        let timeline = TimelineBuilder.build(
            messages: [],
            events: [
                toolEvent(seq: 1, session: threadID, calls: [read, pending], at: "2026-11-29T09:00:10Z"),
                messageEvent(seq: 2, session: threadID, text: "Saving.", at: "2026-11-29T09:00:20Z"),
                toolEvent(seq: 3, session: threadID, calls: [failed], at: "2026-11-29T09:00:30Z"),
            ],
            sessionID: threadID
        )
        let items = try XCTUnwrap(timeline.turns.first).items
        XCTAssertEqual(items.count, 3)
        guard case let .tools(work, _, _) = items.last else { return XCTFail("Missing rejection") }
        XCTAssertEqual(work.map(\.status), ["failed"])
    }

    func testAnAssistantMessagesOwnPublishCallShowsAsACard() {
        let block = MessageBlock(
            type: "tool", text: nil, id: "block-app", name: "create_artifact", uri: nil, mimeType: nil, size: nil, serverPath: nil,
            inputJSON: #"{"title":"Habit tracker"}"#,
            result: #"{"app_id":"app_1","title":"Habit tracker","kind":"artifact"}"#
        )
        let read = MessageBlock(
            type: "tool", text: nil, id: "block-read", name: "Read", uri: nil, mimeType: nil, size: nil, serverPath: nil,
            inputJSON: "{}", result: "ok"
        )
        let groups = ToolRendering.displayGroups(blocks: [read, block])
        XCTAssertEqual(groups.map(\.id), ["run:block-read", "app:block-app"])
        XCTAssertTrue(ToolRendering.searchableText(groups: groups).contains("Saved to your Artifacts"))
    }

    // MARK: - A bot's chat

    func testABotChatShowsWhatJazPresentedAndEachAppOnce() throws {
        let artifact = presentedEvent(seq: 3, presented: true)
        let unpresented = presentedEvent(seq: 4, presented: false)
        let saving = call(id: "call-app", status: "in_progress", output: nil)
        let done = call(id: "call-app", output: .string(#"{"app_id":"app_tracker","title":"Habit tracker","kind":"artifact"}"#))
        let draft = call(id: "call-draft", output: .string(draftText(expires: "2099-01-01T00:00:00Z")))
        let sideChat = call(id: "call-side", output: .string(#"{"app_id":"app_side","title":"Side app"}"#))
        var events = [
            artifact,
            unpresented,
            toolEvent(seq: 5, session: botID, calls: [saving], at: "2026-11-29T09:01:00Z"),
            toolEvent(seq: 6, session: botID, calls: [done], at: "2026-11-29T09:01:05Z"),
            toolEvent(seq: 7, session: botID, calls: [draft], at: "2026-11-29T09:02:00Z"),
        ]
        var other = toolEvent(seq: 8, session: botID, calls: [sideChat], at: "2026-11-29T09:03:00Z")
        other.acp?.id = "side-chat"
        events.append(other)
        let library = [
            try decodedApp(app(id: "app_tracker", title: "Habit tracker", kind: "artifact", thread: botID, createdAt: "2026-11-29T09:01:05Z")),
            try decodedApp(app(id: "app_older", title: "Reading list", kind: "document", thread: botID, createdAt: "2026-11-28T08:00:00Z")),
            try decodedApp(app(id: "app_digest", title: "Team digest", kind: "artifact", thread: botID, createdAt: "2026-11-29T09:05:00Z")),
        ]

        let log = BotChatBuilder.build(messages: [], events: events, apps: library, savedDrafts: ["draft_1": library[2]])

        XCTAssertEqual(log.entries.map(\.id), ["app:app_older", "\(botID):3", "app:call-app", "app:call-draft"])
        guard case let .presented(shown) = log.entries[1].content, case .artifact = shown.surface else {
            return XCTFail("A presented artifact is an entry of the chat")
        }
        XCTAssertEqual(log.entries[0].content, .app(.saved(id: "app_older", title: "Reading list", kind: .document)))
        XCTAssertEqual(log.entries[2].content, .app(.saved(id: "app_tracker", title: "Habit tracker", kind: .artifact)))
        guard case .app(.pending) = log.entries[3].content else {
            return XCTFail("A draft waits in the chat where it was staged")
        }
    }

    func testABotChatDrawsItsArtifactAndItsAppsAndOpensASavedOne() async throws {
        try await showShell(.bot(botID))

        let words = try await screenWords(showing: "Saved to your Artifacts")
        XCTAssertTrue(words.contains("Review permissions"), words)
        XCTAssertTrue(words.contains("Workout chart"), words)
        XCTAssertTrue(words.contains("Habit tracker"), words)
        XCTAssertTrue(words.contains("Saved to your Artifacts"), words)
        XCTAssertTrue(words.contains("Team digest"), words)
        XCTAssertTrue(words.contains("Needs approval"), words)
        let drew = await settle {
            let pages = self.window?.descendants(of: WKWebView.self) ?? []
            return !pages.isEmpty && pages.allSatisfy { !$0.isLoading }
        }
        XCTAssertTrue(drew, "The artifact draws inline, as in a thread")
        try await pictures("bot-chat")

        await press("Open")
        let opened = try await screenWords(showing: "Count 0")
        XCTAssertTrue(opened.contains("Count 0"), "The saved app runs beside its chat: \(opened)")
        XCTAssertEqual(services.navigation.route, .bot(botID), "The chat stays beneath the app")
        try await pictures("bot-chat-app-open")
    }

    func testApprovingADraftSavesItAndItsCardBecomesTheApp() async throws {
        try await showShell(.bot(botID))
        _ = try await screenWords(showing: "Saved to your Artifacts")

        await press("Review permissions")
        let asked = try await screenWords(showing: "Allow and save")
        XCTAssertTrue(asked.contains("Team digest"), asked)
        XCTAssertTrue(asked.contains("billed to whoever"), asked)
        XCTAssertTrue(asked.contains("Call tools"), asked)
        XCTAssertTrue(asked.replacing(" ", with: "").contains("gmail.search"), asked)
        XCTAssertTrue(asked.contains("Only Jaz on a computer grants this"), asked)
        XCTAssertTrue(writes.isEmpty, "Nothing is saved before the person allows it")
        try await pictures("app-approval")

        await press("Allow and save")
        let approved = await settle { self.writes.count == 1 }
        XCTAssertTrue(approved)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.method, "PUT", "A draft for an app published earlier is its next version")
        XCTAssertEqual(write.path, "/v1/apps/app_digest")
        XCTAssertEqual(write.body as? [String: String], ["draft_id": "draft_1", "bundle_sha256": "sha-1"])

        let closed = await settle { self.window?.rootViewController?.presentedViewController == nil }
        XCTAssertTrue(closed, "The approval closes once the app is saved")
        let words = try await screenWords(showing: "Saved to your Artifacts")
        XCTAssertFalse(words.contains("Review permissions"), words)
        XCTAssertEqual(services.appLibrary.savedDrafts["draft_1"]?.id, "app_digest")
        try await pictures("app-approved")
    }

    // MARK: - A thread

    func testAThreadShowsItsPublishedAppBesideTheAnswer() async throws {
        try await showShell(.session(threadID))

        let words = try await screenWords(showing: "Saved to your Artifacts")
        XCTAssertTrue(words.contains("Habit tracker"), words)
        XCTAssertTrue(words.contains("Saved to your Artifacts"), words)
        XCTAssertTrue(words.contains("Your tracker is saved"), words)
        try await pictures("thread-app-card")

        await press("Open")
        let opened = try await screenWords(showing: "Count 0")
        XCTAssertTrue(opened.contains("Count 0"), opened)
        XCTAssertEqual(services.navigation.route, .session(threadID))
    }

    // MARK: - Save as artifact

    func testInlineWidgetKeepsItsReadingWidthInAWideThread() async throws {
        let artifact = ArtifactEvent(title: "Workout chart", widgetCode: chart, artifactType: "svg")
        show(ArtifactCard(artifact: artifact).frame(width: 920))
        let ready = await settle { self.window?.descendants(of: WKWebView.self).first?.bounds.width ?? 0 > 0 }
        XCTAssertTrue(ready)
        let page = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        XCTAssertLessThanOrEqual(page.bounds.width, 680)
    }

    func testAnArtifactSavesAsAnAppInOneTapAndOpensFromItsSheet() async throws {
        let artifact = ArtifactEvent(title: "Workout chart", widgetCode: chart, artifactType: "svg")
        show(
            ScrollView { ArtifactCard(artifact: artifact).padding(16) }
                .background(JazTheme.bg)
                .environment(\.transcriptSessionID, threadID)
        )
        _ = try await screenWords(showing: "Expand")
        await press("Expand")
        let ready = await settle { (self.window?.trailingBarSymbols ?? []).contains("plus.app") }
        XCTAssertTrue(ready, "\(window?.trailingBarSymbols ?? [])")
        let sheet = try XCTUnwrap(window?.rootViewController?.presentedViewController?.view)
        XCTAssertTrue(sheet.descendants(of: UISegmentedControl.self).isEmpty)
        let web = try XCTUnwrap(sheet.descendants(of: WKWebView.self).first)
        let drawn = await web.value(of: "document.querySelector('svg text')?.textContent", becomes: "Workouts each week")
        XCTAssertTrue(drawn)
        try await pictures("artifact-sheet")

        await press("Save as artifact")
        let posted = await settle { self.writes.count == 1 }
        XCTAssertTrue(posted)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.method, "POST")
        XCTAssertEqual(write.path, "/v1/apps")
        XCTAssertEqual(write.body["title"] as? String, "Workout chart")
        XCTAssertEqual(write.body["kind"] as? String, "artifact")
        XCTAssertEqual(write.body["html"] as? String, chart)
        XCTAssertEqual(write.body["source_thread_id"] as? String, threadID)
        XCTAssertEqual(write.body["capabilities"] as? [String], ["storage:personal"], "A saved artifact asks for nothing that needs approval")

        _ = try await screenWords(showing: "Saved to your Artifacts")
        XCTAssertEqual(services.appLibrary.app(id: "app_saved_1")?.title, "Workout chart")
        XCTAssertFalse((window?.trailingBarSymbols ?? []).contains("plus.app"), "A saved artifact is not offered again")
        try await pictures("artifact-saved")

        await press("Open")
        let opened = await settle {
            (self.window?.descendants(of: UINavigationBar.self) ?? []).contains { ($0.items?.count ?? 0) > 1 }
        }
        XCTAssertTrue(opened, "The saved app opens within the sheet")
    }

    func testReaderSavesHTMLFromItsSandboxedPreview() async throws {
        try await checkFile("report.html", content: page, probe: "document.querySelector('button')?.textContent", expected: "Count")
    }

    func testReaderSavesSVGFromAPassiveImage() async throws {
        try await checkFile("chart.svg", content: chart, probe: "document.images[0]?.src.split(',')[0]", expected: "data:image/svg+xml;base64")
    }

    private func checkFile(_ name: String, content: String, probe: String, expected: String) async throws {
        let path = "/workspace/notes/" + name
        show(ThreadContentSheet(sessionID: threadID, destination: .file(FileReference(path: path, line: nil))))
        let ready = await settle { (self.window?.trailingBarSymbols ?? []).contains("plus.app") }
        XCTAssertTrue(ready)
        let web = try XCTUnwrap(window?.descendants(of: WKWebView.self).first)
        let loaded = await web.value(of: probe, becomes: expected)
        XCTAssertTrue(loaded)
        await press("Save as artifact")
        let posted = await settle { self.writes.count == 1 }
        XCTAssertTrue(posted)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.body["kind"] as? String, "artifact")
        XCTAssertEqual(write.body["title"] as? String, name)
        XCTAssertEqual(write.body["source_key"] as? String, path)
        XCTAssertEqual(write.body["source_thread_id"] as? String, threadID)
        XCTAssertEqual(write.body["entry"] as? String, "index." + (path as NSString).pathExtension)
        XCTAssertEqual(write.body["html"] as? String, content)
    }

    func testAMarkdownDocumentSavesAsAnAppUnderItsHeading() async throws {
        show(ThreadContentSheet(sessionID: threadID, destination: .file(FileReference(path: "/workspace/notes/field-notes.md", line: nil))))
        let ready = await settle { (self.window?.trailingBarSymbols ?? []).contains("plus.app") }
        XCTAssertTrue(ready, "\(window?.trailingBarSymbols ?? [])")
        try await pictures("document-reader")

        await press("Save as artifact")
        let posted = await settle { self.writes.count == 1 }
        XCTAssertTrue(posted)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.body["title"] as? String, "Field notes")
        XCTAssertEqual(write.body["kind"] as? String, "document")
        XCTAssertEqual(write.body["markdown"] as? String, notes)
        XCTAssertNil(write.body["html"])
        XCTAssertEqual(write.body["source_thread_id"] as? String, threadID)

        _ = try await screenWords(showing: "Saved to your Artifacts")
        try await pictures("document-saved")

        await press("Open")
        let opened = await settle { self.window?.descendants(of: UINavigationBar.self).first?.items?.count == 2 }
        XCTAssertTrue(opened, "The saved document opens as an app in the same sheet")
    }

    func testADocumentWithoutAHeadingSavesUnderItsFileNameAndNamesNoThread() async throws {
        let bundle = AppBundleInput.document(markdown: "No heading here", path: "/workspace/plan.md", sourceThreadID: "")
        XCTAssertEqual(bundle.title, "plan.md")
        try await services.appLibrary.saveApp(bundle)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.body["title"] as? String, "plan.md")
        XCTAssertNil(write.body["source_thread_id"], "A document read outside a thread is saved from none")
    }

    // MARK: - The server

    private func respond(to request: URLRequest) async throws -> (Int, Data) {
        let url = try XCTUnwrap(request.url)
        let method = request.httpMethod ?? "GET"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        let parts = url.path.split(separator: "/").map(String.init)
        switch (method, url.path) {
        case ("GET", "/v1/bots"):
            return (200, try json(["bots": [[
                "id": botID, "kind": "bot", "name": "Maker", "avatar": ["shape": "blob", "color": "teal"],
                "unread": false, "status": "idle", "updated_at": "2026-11-29T09:10:00Z",
            ]]]))
        case ("GET", "/v1/threads"):
            return (200, try json(["threads": [session(threadID, title: "Habit tracker")]]))
        case ("GET", "/v1/threads/\(botID)/messages"):
            return (200, try json(botHistory()))
        case ("GET", "/v1/threads/\(threadID)/queue"):
            return (200, Data(ThreadWireFixture.queue().utf8))
        case ("GET", "/v1/threads/\(threadID)/messages"):
            return (200, try json(threadHistory()))
        case ("GET", "/v1/sessions/\(threadID)/file"):
            let path = item("path")
            let content = path.hasSuffix(".svg") ? chart : path.hasSuffix(".html") ? page : notes
            return (200, try JSONEncoder().encode(SessionFileRead(path: path, content: content, size: content.utf8.count)))
        case ("GET", "/v1/apps"):
            let thread = item("source_thread_id")
            return (200, try json(["apps": saved.filter { thread.isEmpty || $0["source_thread_id"] as? String == thread }]))
        case ("POST", "/v1/apps"),
             ("PUT", _) where parts.starts(with: ["v1", "apps"]):
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            writes.append((method, url.path, body))
            let draft = body["draft_id"] != nil
            let made = app(
                id: draft ? "app_digest" : "app_saved_\(writes.count)",
                title: draft ? "Team digest" : body["title"] as? String ?? "",
                kind: body["kind"] as? String ?? "artifact",
                thread: body["source_thread_id"] as? String ?? botID,
                createdAt: "2026-11-29T09:20:00Z"
            )
            saved.append(made)
            return (method == "POST" ? 201 : 200, try json(["app": made]))
        case ("POST", _) where parts.last == "ticket":
            return (200, try json(["ticket": "ticket", "entry_path": parts[2] == "app_tracker" ? "index.html" : "index.md"]))
        case ("GET", _) where parts.first == "app-content":
            let page = "<!doctype html><html><body><main><h1>Habit tracker</h1><p>Count 0</p></main></body></html>"
            return (200, Data((parts.last == "app_tracker" ? page : notes).utf8))
        case ("GET", _) where parts.last == "events":
            // The chat's live stream stays open and quiet.
            try await Task.sleep(for: .seconds(30))
            return (200, Data())
        default:
            return (200, Data("{}".utf8))
        }
    }

    private func botHistory() -> [String: Any] {
        func said(_ seq: Int, _ speaker: String, _ text: String, at: String) -> [String: Any] {
            ["session_id": botID, "seq": seq, "type": "room_message", "at": at,
             "room_message": ["speaker": speaker, "bot_id": botID, "name": "Maker", "text": text]]
        }
        let events: [[String: Any]] = [
            said(1, "user", "Chart my workouts and turn the tracker into an app", at: "2026-11-29T09:00:00Z"),
            said(2, "bot", "Here is the chart. The tracker is in your Apps, and a weekly digest waits for your approval.", at: "2026-11-29T09:00:30Z"),
            ["session_id": botID, "seq": 3, "type": "artifact", "at": "2026-11-29T09:00:40Z",
             "artifact": ["kind": "artifact", "presented": true,
                          "artifact": ["title": "Workout chart", "widget_code": chart, "artifact_type": "svg"]]],
            toolEventJSON(seq: 4, session: botID, name: "create_artifact", output: draftText(expires: "2099-01-01T00:00:00Z"), at: "2026-11-29T09:03:10Z"),
        ]
        return [
            "session": session(botID, title: "Maker", bot: true),
            "messages": [], "events": events, "has_earlier": false, "history_revision": 1, "latest_event_seq": 4,
        ]
    }

    private func threadHistory() -> [String: Any] {
        let events: [[String: Any]] = [
            toolEventJSON(seq: 2, session: threadID, name: "Read", output: "ok", at: "2026-11-29T09:00:10Z"),
            toolEventJSON(
                seq: 3, session: threadID, name: "create_artifact",
                output: #"{"app_id":"app_tracker","title":"Habit tracker","kind":"artifact","version":1}"#,
                at: "2026-11-29T09:00:30Z"
            ),
            ["session_id": threadID, "seq": 4, "type": "acp_message", "at": "2026-11-29T09:00:40Z",
             "content": "Your tracker is saved. Open it from the card above, or from Apps.",
             "acp": acp(threadID, state: "idle")],
        ]
        return [
            "session": session(threadID, title: "Habit tracker"),
            "messages": [["seq": 1, "role": "user", "content": "Turn my habit tracker into an app", "blocks": [], "created_at": "2026-11-29T09:00:00Z"]],
            "events": events, "has_earlier": false, "history_revision": 1, "latest_event_seq": 4,
            "oldest_seq":0,
        ]
    }

    private func session(_ id: String, title: String, bot: Bool = false) -> [String: Any] {
        var session: [String: Any] = [
            "id": id, "slug": id, "title": title, "runtime": "acp", "status": "idle",
            "created_at": "2026-11-29T08:00:00Z", "updated_at": "2026-11-29T09:10:00Z", "last_attention_at": "2026-11-29T09:10:00Z",
        ]
        if bot {
            session["source_type"] = "bot"
        }
        return session
    }

    private func acp(_ id: String, state: String) -> [String: Any] {
        ["id": id, "slug": id, "agent": "codex", "session_id": id, "state": state]
    }

    private func toolEventJSON(seq: Int, session: String, name: String, output: String, at: String) -> [String: Any] {
        var job = acp(session, state: "running")
        job["tool_calls"] = [["id": "call-\(seq)", "title": name, "tool_name": name, "status": "completed", "raw_input": [String: Any](), "raw_output": output]]
        return ["session_id": session, "seq": seq, "type": "acp_tool", "at": at, "acp": job]
    }

    private func app(id: String, title: String, kind: String, thread: String, createdAt: String) -> [String: Any] {
        ["id": id, "title": title, "kind": kind, "visibility": "private", "current_version": 1, "is_owner": true,
         "status": "active", "source_thread_id": thread, "capabilities": ["storage:personal"],
         "created_at": createdAt, "updated_at": createdAt]
    }

    private func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }

    // MARK: - Fixtures

    private func draftText(expires: String) -> String {
        #"{"note":"Not saved yet.","draft_id":"draft_1","bundle_sha256":"sha-1","target_app_id":"app_digest","title":"Team digest","kind":"artifact","capabilities":["storage:personal","ai:complete","tools:call","desktop:files"],"allowed_tools":["gmail.search"],"expires_at":"\#(expires)"}"#
    }

    private func call(id: String = "call-1", name: String = "create_artifact", status: String = "completed", output: JSONValue?) -> ACPToolCall {
        ACPToolCall(id: id, title: name, status: status, toolName: name, rawInput: .object([:]), rawOutput: output)
    }

    private func toolEvent(seq: Int, session: String, calls: [ACPToolCall], at: String) -> SessionEvent {
        SessionEvent(seq: seq, sessionID: session, type: "acp_tool", acp: job(session, calls: calls), at: at)
    }

    private func messageEvent(seq: Int, session: String, text: String, at: String) -> SessionEvent {
        SessionEvent(seq: seq, sessionID: session, type: "acp_message", content: text, acp: job(session, calls: nil), at: at)
    }

    private func job(_ id: String, calls: [ACPToolCall]?) -> ACPEvent {
        ACPEvent(
            id: id, slug: id, title: nil, parentID: nil, agent: "codex", sessionID: id, state: "running", stopReason: nil,
            assistant: nil, thought: nil, error: nil, modes: nil, plan: nil, toolCalls: calls, permissions: nil
        )
    }

    private func presentedEvent(seq: Int, presented: Bool) -> SessionEvent {
        SessionEvent(
            seq: seq, sessionID: botID, type: "artifact",
            presentation: PresentationEvent(
                kind: "artifact", presented: presented,
                artifact: ArtifactEvent(title: "Workout chart", widgetCode: chart, artifactType: "svg")
            ),
            at: "2026-11-29T09:00:40Z"
        )
    }

    private func decodedApp(_ fields: [String: Any]) throws -> PublishedApp {
        try JSONDecoder().decode(PublishedApp.self, from: json(fields))
    }

    // MARK: - The screen

    /// Opens a chat in the app's own shell, as a tap on Home does.
    private func showShell(_ route: NavigationStore.Route) async throws {
        if case .bot = route {
            services.navigation.showHome(.bots)
        } else {
            services.navigation.showHome(.chats)
        }
        await services.bots.refresh()
        show(AppShellView())
        try await Task.sleep(for: .milliseconds(800))
        services.navigation.route = route
        try await Task.sleep(for: .milliseconds(900))
    }

    /// Shows a view with the stores and the look the app gives every screen.
    private func show(_ root: some View) {
        let view = root
            .environment(services: services)
            // A chat reads what changed while the app was away once it is in front.
            .environment(\.scenePhase, .active)
            .tint(JazTheme.primary)
            .font(JazFont.ui(15))
        window = try? showInWindow(view, size: CGSize(width: 402, height: 874)).window
    }

    private func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) async {
        let pressed = await window?.activate(label) ?? false
        XCTAssertTrue(pressed, "Nothing on screen is named \(label)", file: file, line: line)
    }

    private func screenWords(showing expected: String) async throws -> String {
        try await recognizedText(in: try XCTUnwrap(window), showing: expected)
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        guard let window else { return false }
        return await layoutSettles(window, within: .seconds(8), until: condition)
    }

    /// Keeps a light and a dark picture of the screen with the test's
    /// results, and in `JAZ_SHOTS_DIR` when a run names one.
    private func pictures(_ name: String) async throws {
        let window = try XCTUnwrap(window)
        for (style, suffix) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(for: .milliseconds(700))
            attachPicture(of: window, named: "\(name)-\(suffix)")
            if let folder = ProcessInfo.processInfo.environment["JAZ_SHOTS_DIR"] {
                try window.picture().pngData()?.write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(suffix).png"))
            }
        }
        window.overrideUserInterfaceStyle = .unspecified
    }
}
