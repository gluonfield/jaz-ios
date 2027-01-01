import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import jaz

/// The Artifacts library and what opens from it, against a local server's library.
@MainActor
final class AppLibraryTests: XCTestCase {
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var services: AppServices!
    private var connection: ConnectionStore { services.connection }
    private var navigation: NavigationStore { services.navigation }
    private var library: AppLibraryStore { services.appLibrary }
    private var window: UIWindow?
    /// Whether the server has the `/v1/apps` routes at all.
    private var hasLibrary = true
    private var hasBoards = true
    private var storage: [String: String] = [:]
    private var requests: [String] = []

    private var tracker = """
    <!doctype html><html><head><title>Habit tracker</title></head><body>
    <main><h1>Habit tracker</h1><p id="count">Loading</p><button id="add">Add</button></main>
    <script>
      const show = (count) => { document.getElementById('count').textContent = 'Count ' + count; };
      let count = 0;
      window.jaz.storage.get('count').then((entry) => { count = Number(entry?.value || 0); show(count); });
      document.getElementById('add').onclick = async () => {
        count += 1;
        await window.jaz.storage.set('count', String(count));
        show(count);
      };
    </script></body></html>
    """

    private let brief = """
    # Quarterly brief

    Revenue grew in every region.

    ```jaz-artifact Regional split
    <svg viewBox="0 0 200 60"><rect width="120" height="60" fill="#185FA5"/><text x="8" y="34">North</text></svg>
    ```
    """

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "AppLibraryTests.\(UUID().uuidString)"))
        StubBackendURLProtocol.handler = { [unowned self] request in
            try respond(to: request)
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).apps.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testALocalServersLibraryListsEveryKindAndIsRememberedOnceItAnswers() async throws {
        XCTAssertFalse(library.isAvailable, "A local server has no Artifacts library until it has answered")

        await library.refresh()

        XCTAssertTrue(library.isAvailable)
        XCTAssertEqual(library.apps.map(\.id), ["app_tracker", "app_brief", "brd_ops"])
        XCTAssertEqual(library.apps.map(\.appKind), [.artifact, .document, .board])
        XCTAssertTrue(library.apps.allSatisfy(\.isOwn))
        let relaunched = AppLibraryStore(connection: connection, defaults: defaults)
        XCTAssertTrue(relaunched.isAvailable, "The Artifacts library is there at the next launch, before the server answers")

        hasLibrary = false
        await library.refresh()

        XCTAssertFalse(library.isAvailable, "A server from before the library has no Artifacts library")
        XCTAssertTrue(library.hasLoaded, "Its library has been read: an app linked to there is gone, not loading")
        XCTAssertNil(library.error)
        XCTAssertTrue(library.apps.isEmpty)
        XCTAssertFalse(AppLibraryStore(connection: connection, defaults: defaults).isAvailable)
    }

    func testShelvesFilterByKindAndSearchAndNameWhoseAppsTheyAre() {
        let own = PublishedApp(id: "a", title: "Habit tracker", description: "Daily streaks", kind: "artifact", visibility: "private")
        let team = PublishedApp(id: "b", title: "Launch plan", kind: "document", visibility: "team", isOwner: true)
        let shared = PublishedApp(id: "c", title: "Ops board", kind: "board", visibility: "team", ownerDisplayName: "Maya")

        XCTAssertEqual(AppShelf.shelves(of: [own, team], kind: nil, query: ""), [AppShelf(apps: [own, team])])
        XCTAssertEqual(
            AppShelf.shelves(of: [own, team, shared], kind: nil, query: ""),
            [AppShelf(title: "Yours", apps: [own, team]), AppShelf(title: "Shared with you", apps: [shared])]
        )
        XCTAssertEqual(AppShelf.shelves(of: [own, team, shared], kind: .document, query: " "), [AppShelf(apps: [team])])
        XCTAssertEqual(AppShelf.shelves(of: [own, team, shared], kind: nil, query: "STREAK"), [AppShelf(apps: [own])])
        XCTAssertEqual(AppShelf.shelves(of: [own, team, shared], kind: .board, query: "ops"), [AppShelf(title: "Shared with you", apps: [shared])])
        XCTAssertEqual(AppShelf.shelves(of: [own, team, shared], kind: .artifact, query: "plan"), [])
    }

    func testBoardsListUnderTheirOwnTabAndEveryOtherAppUnderApps() {
        let page = PublishedApp(id: "a", title: "Habit tracker", kind: "artifact")
        let unkinded = PublishedApp(id: "b", title: "Saved before kinds")
        let document = PublishedApp(id: "c", title: "Launch plan", kind: "document")
        let board = PublishedApp(id: "d", title: "Ops board", kind: "board")
        let library = [page, board, unkinded, document]

        XCTAssertEqual(library.filter(AppLibraryTab.apps.holds), [page, unkinded, document])
        XCTAssertEqual(library.filter(AppLibraryTab.boards.holds), [board])
    }

    func testALinkOpensAnAppAboveTheRoot() throws {
        navigation.open(try XCTUnwrap(JazDeepLink.parse(try XCTUnwrap(URL(string: "jaz://apps/app_tracker")))))
        XCTAssertEqual(navigation.path, [.publishedApp("app_tracker")], "Back from a linked app leads to the root")
        navigation.open(try XCTUnwrap(JazDeepLink.parse(try XCTUnwrap(URL(string: "jaz://apps/crm/customers")))))
        XCTAssertEqual(navigation.route, .app(serverID: "crm", tool: "customers"), "A connected app keeps its own link")
    }

    func testAnAppOpenedFromTheLibraryGoesBackToIt() {
        navigation.showAppLibrary()
        navigation.showPublishedApp("app_tracker")
        XCTAssertEqual(navigation.path, [.appLibrary, .publishedApp("app_tracker")])
        navigation.showPublishedApp("brd_ops")
        XCTAssertEqual(navigation.path, [.appLibrary, .publishedApp("brd_ops")], "Another app takes the open one's place")

        navigation.showFeed()
        XCTAssertEqual(navigation.path, [.feed], "Any other page closes the library")
    }

    func testARootOnceStoredAsAppsOrBoardsOpensOnChats() {
        for stored in ["apps", "boards"] {
            defaults.set(stored, forKey: "homeScreen")
            XCTAssertEqual(NavigationStore(defaults: defaults).home, .chats, stored)
        }
    }

    func testAppsOpensAboveChatsAndAnAppGoesBackToItsTab() async throws {
        await library.refresh()
        show(AppShellView())
        let shown = try XCTUnwrap(window)
        _ = await settle { self.navigationStack != nil }
        let stack = try XCTUnwrap(navigationStack)
        XCTAssertEqual(stack.navigationBar.items?.map(\.title), ["Chats"])
        XCTAssertFalse(shown.trailingBarSymbols.contains("square.grid.2x2"), "The switch holds Chats and Bots alone")

        navigation.showAppLibrary()
        var words = try await screenWords(showing: "Quarterly brief")
        for listed in ["Artifacts", "Boards", "Habit tracker", "Quarterly brief"] {
            XCTAssertTrue(words.contains(listed), "\(listed) is missing from: \(words)")
        }
        XCTAssertEqual(stack.navigationBar.items?.map(\.title), ["Chats", "Artifacts"], "The library opens above the root, with a way back")
        XCTAssertEqual(navigation.home, .chats)

        try chooseTab(.boards)
        navigation.showPublishedApp("brd_ops")
        var settled = await settle { stack.navigationBar.items?.map(\.title) == ["Chats", "Artifacts", "Ops board"] }
        XCTAssertTrue(settled, "\(stack.navigationBar.items?.map(\.title) ?? [])")

        stack.popViewController(animated: false)
        settled = await settle { self.navigation.path == [.appLibrary] }
        XCTAssertTrue(settled, "Back from an app leads to the library: \(navigation.path)")
        words = try await screenWords(showing: "Ops board")
        XCTAssertTrue(words.contains("Ops board"), "The library is still on Boards: \(words)")
        XCTAssertFalse(words.contains("Habit tracker"), words)

        stack.popViewController(animated: false)
        settled = await settle { self.navigation.path.isEmpty }
        XCTAssertTrue(settled, "Back from the library leads to Chats: \(navigation.path)")
    }

    func testAnAppMayOnlyAskForWhatItDeclares() throws {
        let app = PublishedApp(
            id: "app_tracker", title: "Habit tracker",
            capabilities: ["storage:personal", "tools:call"], allowedTools: ["crm.search"]
        )

        XCTAssertEqual(
            try AppBridgeCall(method: "storage.set", params: ["key": .string("count"), "value": .string("2"), "expectedRevision": .integer(3)], app: app),
            .storageSet(key: "count", value: "2", scope: .personal, expectedRevision: 3)
        )
        XCTAssertEqual(
            try AppBridgeCall(method: "tools.call", params: ["tool": .string("crm.search"), "arguments": .object(["q": .string("acme")])], app: app),
            .toolCall(tool: "crm.search", arguments: .object(["q": .string("acme")]), alias: nil)
        )
        XCTAssertThrowsError(try AppBridgeCall(method: "storage.get", params: ["key": .string("count"), "shared": .bool(true)], app: app)) {
            XCTAssertEqual($0 as? AppBridgeError, .undeclared("storage:shared"))
        }
        XCTAssertThrowsError(try AppBridgeCall(method: "tools.call", params: ["tool": .string("crm.delete")], app: app)) {
            XCTAssertEqual($0 as? AppBridgeError, .toolNotAllowed("crm.delete"))
        }
        XCTAssertThrowsError(try AppBridgeCall(method: "ai.complete", params: ["prompt": .string("Hi")], app: app)) {
            XCTAssertEqual($0 as? AppBridgeError, .undeclared("ai:complete"))
        }
        XCTAssertThrowsError(try AppBridgeCall(method: "desktop.notify", params: [:], app: app)) {
            XCTAssertEqual($0 as? AppBridgeError, .unavailable("desktop.notify"))
        }
    }

    func testASharedWriteWaitsForOneYesAndPersonalStorageNeverAsks() async throws {
        let app = PublishedApp(id: "app_tracker", title: "Habit tracker", capabilities: ["storage:personal", "storage:shared"])
        let host = AppBridgeHost(app: app, repository: connection.appLibraryRepository, defaults: defaults)

        let missing = try await host.answer(method: "storage.get", params: ["key": .string("count")])
        XCTAssertEqual(missing, "null", "A key never written reads as null")
        _ = try await host.answer(method: "storage.set", params: ["key": .string("count"), "value": .string("4")])
        XCTAssertFalse(host.asksSharedWrite)
        XCTAssertEqual(storage["personal/count"], "4")

        let sharedWrite: [String: JSONValue] = ["key": .string("team total"), "value": .string("9"), "shared": .bool(true)]
        let declined = Task { try await host.answer(method: "storage.set", params: sharedWrite) }
        try await waitUntil { host.asksSharedWrite }
        host.answerSharedWrite(false)
        do {
            _ = try await declined.value
            XCTFail("A declined shared write must not be sent")
        } catch {
            XCTAssertEqual(error as? AppBridgeError, .sharedWriteDeclined)
        }
        XCTAssertNil(storage["shared/team total"])

        let allowed = Task { try await host.answer(method: "storage.set", params: sharedWrite) }
        try await waitUntil { host.asksSharedWrite }
        host.answerSharedWrite(true)
        _ = try await allowed.value
        XCTAssertEqual(storage["shared/team total"], "9")
        _ = try await host.answer(method: "storage.delete", params: ["key": .string("team total"), "shared": .bool(true), "expectedRevision": .integer(1)])
        XCTAssertFalse(host.asksSharedWrite, "One yes covers the app from then on")
        XCTAssertNil(storage["shared/team total"])
        XCTAssertTrue(requests.contains("DELETE /v1/apps/app_tracker/kv/team%20total?scope=shared If-Match=\"rev-1\""), "\(requests)")

        let listed = try await host.answer(method: "storage.list", params: ["prefix": .string("cou")])
        XCTAssertEqual(JSONValue(text: listed), .object(["items": .array([.object(["key": .string("count"), "value": .string("4")])])]))
    }

    func testTheAppsLibraryKeepsBoardsUnderTheirOwnTabAndPreviewsWhatHasAPage() async throws {
        await library.refresh()
        show(NavigationStack { AppLibraryView() })
        var words = try await screenWords(showing: "Quarterly brief")
        for shown in ["Artifacts", "Boards", "Habit tracker", "Quarterly brief", "Interactive", "Documents"] {
            XCTAssertTrue(words.contains(shown), "\(shown) is missing from: \(words)")
        }
        XCTAssertFalse(words.contains("Ops board"), "A board lists under Boards alone: \(words)")
        let shown = try XCTUnwrap(window)
        XCTAssertFalse(shown.trailingBarSymbols.contains("plus"), "Artifacts has nothing to create")

        let page = AppPagePreviewRenderer.Page(html: tracker, colorScheme: .dark)
        let previewed = await settle {
            AppPagePreviewRenderer.shared.cached(page) != nil
                && self.library.contents[.init(id: "app_brief", contentKey: .legacyRevision(1))] == .loaded(.markdown(self.brief))
        }
        XCTAssertTrue(previewed, "A card previews the page or document its app opens with")
        XCTAssertTrue(storage.isEmpty, "A preview stores nothing")
        try await picture("apps-library")

        try chooseTab(.boards)
        words = try await screenWords(showing: "Ops board")
        XCTAssertTrue(words.contains("Ops board"), words)
        for hidden in ["Habit tracker", "Quarterly brief", "Interactive", "Documents"] {
            XCTAssertFalse(words.contains(hidden), "\(hidden) belongs to Apps: \(words)")
        }
        XCTAssertTrue(shown.trailingBarSymbols.contains("plus"), "A board is created from Boards")
        XCTAssertFalse(requests.contains { $0.hasPrefix("POST /v1/apps/brd_ops/ticket") }, "A board has no entry file to preview")
        try await picture("apps-boards")
    }

    func testPreviewDoesNotFollowAnAppIDAndRevisionAcrossServers() async throws {
        let source = AppContentSource(id: "app_tracker", contentKey: .legacyRevision(3))
        func drawTracker() async {
            show(AppPreview(kind: .artifact, source: source))
            let page = AppPagePreviewRenderer.Page(html: tracker, colorScheme: .dark)
            let drawn = await settle {
                self.library.contents[source] == .loaded(.html(self.tracker))
                    && AppPagePreviewRenderer.shared.cached(page) != nil
            }
            XCTAssertTrue(drawn)
            close()
        }

        await drawTracker()
        connection.signOut()
        library.reset()
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).apps.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        tracker = "<h1>Another workspace</h1>"
        await drawTracker()
    }

    func testALibraryWithoutBoardsOffersTheFirstOneUnderBoardsAlone() async throws {
        hasBoards = false
        await library.refresh()
        show(NavigationStack { AppLibraryView() })
        var words = try await screenWords(showing: "Quarterly brief")
        XCTAssertFalse(words.contains("New board"), words)

        try chooseTab(.boards)
        words = try await screenWords(showing: "New board")
        for shown in ["No boards yet", "New board"] {
            XCTAssertTrue(words.contains(shown), "\(shown) is missing from: \(words)")
        }
        XCTAssertFalse(words.contains("Habit tracker"), words)
        try await picture("apps-boards-empty")
    }

    func testAPageRunsEdgeToEdgeAndKeepsWhatItStores() async throws {
        await library.refresh()
        let page = try await open("app_tracker")
        let started = await page.reads("Habit tracker Count 0 Add")
        XCTAssertTrue(started)
        XCTAssertEqual(navigationTitle, "Habit tracker")
        let declared = try await page.evaluateJavaScript("window.jaz.capabilities.join(',')") as? String
        XCTAssertEqual(declared, "storage:personal")
        XCTAssertEqual(page.scrollView.contentInset, .zero, "A whole document frames itself")

        _ = try await page.evaluateJavaScript("document.getElementById('add').click(); 0")
        let counted = await page.reads("Habit tracker Count 1 Add")
        XCTAssertTrue(counted)
        XCTAssertEqual(storage["personal/count"], "1")
        try await picture("apps-page")

        _ = try await page.evaluateJavaScript("location.href = 'https://example.invalid/elsewhere'; 0")
        try await Task.sleep(for: .milliseconds(300))
        let stayed = try await page.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(stayed, "Habit tracker", "A page never leaves its sandbox")

        close()
        let reopened = try await open("app_tracker")
        let kept = await reopened.reads("Habit tracker Count 1 Add")
        XCTAssertTrue(kept, "The app finds what it stored when it opens again")
    }

    func testPublishedAppBridgeRejectsAnotherDocument() async throws {
        let page = try await open("app_tracker")
        let ready = await page.value(of: "typeof window.jaz?.storage?.set", becomes: "function")
        XCTAssertTrue(ready)

        page.navigationDelegate = nil
        let otherURL = try XCTUnwrap(URL(string: "https://foreign.invalid/"))
        page.loadHTMLString("<p>Other document</p>", baseURL: otherURL)
        let loaded = await page.reads("Other document")
        XCTAssertTrue(loaded)

        let result = try await page.callAsyncJavaScript(
            """
            return await window.webkit.messageHandlers.jazAppBridge.postMessage({
              method: 'storage.set',
              params: JSON.stringify({key: 'outside', value: 'changed'})
            }).then(() => 'accepted', (error) => String(error))
            """,
            arguments: [:],
            contentWorld: .page
        ) as? String
        XCTAssertTrue(result?.contains("Malformed window.jaz call") == true, result ?? "")
        XCTAssertNil(storage["personal/outside"])
    }

    func testADocumentReadsNativelyWithItsArtifactDrawn() async throws {
        await library.refresh()
        navigation.showPublishedApp("app_brief")
        show(Detail())
        let words = try await screenWords(showing: "Revenue grew")
        XCTAssertTrue(words.contains("Quarterly brief"), words)
        XCTAssertTrue(words.contains("Revenue grew in every region."), words)
        XCTAssertEqual(navigationTitle, "Quarterly brief")

        let drawn = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(drawn, "The document's artifact draws in place")
        let artifact = try XCTUnwrap(webViews.first)
        let svg = await artifact.value(of: "document.querySelector('svg text')?.textContent", becomes: "North")
        XCTAssertTrue(svg)
        let sized = await artifact.value(of: "document.querySelector('svg').getBoundingClientRect().width > 0", becomes: "true")
        XCTAssertTrue(sized, "The artifact has room to draw in")
        try await picture("apps-document")
    }

    func testABoardOpensFromTheSameRouteAsItsTiles() async throws {
        await library.refresh()
        navigation.showPublishedApp("brd_ops")
        show(Detail())
        let loaded = await settle {
            self.library.contents[.init(id: "app_tracker", contentKey: .legacyRevision(3))] == .loaded(.html(self.tracker))
                && self.library.contents[.init(id: "app_brief", contentKey: .legacyRevision(1))] == .loaded(.markdown(self.brief))
        }
        XCTAssertTrue(loaded, "A board draws the same entry files its apps open with")
        XCTAssertEqual(navigationTitle, "Ops board")
        XCTAssertEqual(requests.filter { $0.hasPrefix("GET /app-content/app_tracker") }.count, 1)

        let pageTile = await webView(where: "document.title === 'Habit tracker'")
        let tile = try XCTUnwrap(pageTile, "A tile draws its page on the board")
        let answered = await tile.reads("Habit tracker Count 0 Add")
        XCTAssertTrue(answered, "A tile's page reads its storage as it does when opened")
        let drawnArtifact = await webView(where: "Boolean(document.querySelector('svg text'))")
        let artifact = try XCTUnwrap(drawnArtifact, "A document tile draws its artifact")
        let svg = await artifact.value(of: "document.querySelector('svg text')?.textContent", becomes: "North")
        XCTAssertTrue(svg)
        let words = try recognizedText(in: try XCTUnwrap(window))
        XCTAssertFalse(words.contains("viewBox"), "A document tile shows no artifact source: \(words)")
        try await picture("apps-board")
    }

    func testAnAppThatIsGoneSaysSoInsteadOfLoading() async throws {
        await library.refresh()
        navigation.showPublishedApp("app_deleted")
        show(Detail())
        let words = try await screenWords(showing: "App unavailable")
        XCTAssertTrue(words.contains("App unavailable"), words)
    }

    // MARK: - The server

    private func respond(to request: URLRequest) throws -> (Int, Data) {
        let url = try XCTUnwrap(request.url)
        let method = request.httpMethod ?? "GET"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        let ifMatch = request.value(forHTTPHeaderField: "If-Match").map { " If-Match=\($0)" } ?? ""
        requests.append("\(method) \(url.path(percentEncoded: true))\(url.query.map { "?\($0)" } ?? "")\(ifMatch)")
        guard hasLibrary else {
            return (404, Data("404 page not found".utf8))
        }
        let parts = url.path.split(separator: "/").map(String.init)
        let stem = parts.dropLast().joined(separator: "/")
        switch (method, stem, parts.last ?? "") {
        case ("GET", "v1", "apps"):
            let board = #",{"id":"brd_ops","title":"Ops board","kind":"board","visibility":"private","is_owner":true,"can_edit":true}"#
            return (200, Data(#"""
            {"apps":[
              {"id":"app_tracker","title":"Habit tracker","kind":"artifact","visibility":"private","current_version":3,
               "is_owner":true,"can_edit":true,"capabilities":["storage:personal"],"updated_at":"2026-11-27T09:00:00Z"},
              {"id":"app_brief","title":"Quarterly brief","kind":"document","visibility":"private","current_version":1,"is_owner":true}
              \#(hasBoards ? board : "")
            ]}
            """#.utf8))
        case ("GET", "v1/apps", "brd_ops"):
            return (200, Data(#"{"app":{"id":"brd_ops","title":"Ops board","kind":"board","visibility":"private","is_owner":true}}"#.utf8))
        case ("GET", "v1/apps/brd_ops", "board"):
            return (200, Data(#"""
            {"font_scale":1,"grid_cols":6,"row_height":120,"tiles":[
              {"app":{"id":"app_tracker","title":"Habit tracker","kind":"artifact","current_version":3,"capabilities":["storage:personal"]},"x":0,"y":0,"w":3,"h":2},
              {"app":{"id":"app_brief","title":"Quarterly brief","kind":"document","current_version":1},"x":3,"y":0,"w":3,"h":2}
            ]}
            """#.utf8))
        case ("POST", "v1/apps/app_tracker", "ticket"), ("POST", "v1/apps/app_brief", "ticket"):
            let id = parts[2]
            XCTAssertTrue(query.isEmpty)
            let entry = id == "app_brief" ? "Brief.md" : "index.html"
            return (200, Data(#"{"ticket":"ticket-\#(id)","entry_path":"\#(entry)"}"#.utf8))
        case let ("GET", "app-content", id):
            XCTAssertEqual(item("ticket"), "ticket-\(id)")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "An entry file is read with its ticket alone")
            return (200, Data((id == "app_brief" ? brief : tracker).utf8))
        case ("GET", "v1/apps/app_tracker", "kv"):
            let found = storage.keys.sorted().filter { $0.hasPrefix("\(item("scope"))/\(item("prefix"))") }
            let items = found.map { ["key": String($0.split(separator: "/", maxSplits: 1)[1]), "value": storage[$0] ?? ""] }
            return (200, try JSONSerialization.data(withJSONObject: ["items": items]))
        case let ("GET", "v1/apps/app_tracker/kv", key):
            guard let value = storage["\(item("scope"))/\(key)"] else {
                return (404, Data(#"{"error":"kv key not found"}"#.utf8))
            }
            return (200, try JSONSerialization.data(withJSONObject: ["key": key, "value": value, "revision": 1]))
        case let ("PUT", "v1/apps/app_tracker/kv", key):
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            let scope = try XCTUnwrap(body["scope"] as? String)
            storage["\(scope)/\(key)"] = try XCTUnwrap(body["value"] as? String)
            return (200, try JSONSerialization.data(withJSONObject: ["key": key, "revision": 1]))
        case let ("DELETE", "v1/apps/app_tracker/kv", key):
            storage["\(item("scope"))/\(key)"] = nil
            return (200, Data(#"{"deleted":true}"#.utf8))
        default:
            return (404, Data(#"{"error":"not found"}"#.utf8))
        }
    }

    // MARK: - The opened app

    private func open(_ appID: String) async throws -> WKWebView {
        navigation.showPublishedApp(appID)
        show(Detail())
        let appeared = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(appeared, "The page opens once its entry file is read")
        return try XCTUnwrap(webViews.first)
    }

    /// Shows a view with the stores and the look the app gives every screen.
    private func show(_ root: some View) {
        let view = root
            .environment(services: services)
            .tint(JazTheme.primary)
            .font(JazFont.ui(15))
            .preferredColorScheme(.dark)
        window = try? showInWindow(view, size: CGSize(width: 393, height: 852)).window
    }

    private func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    /// The route an opened app shows, as the app's shell shows it.
    private struct Detail: View {
        @Environment(NavigationStore.self) private var navigation

        var body: some View {
            NavigationStack {
                if case let .publishedApp(id) = navigation.route {
                    PublishedAppView(appID: id)
                }
            }
        }
    }

    /// The web view whose page a script says yes to, once one has loaded.
    private func webView(where script: String) async -> WKWebView? {
        for _ in 0..<160 {
            for view in webViews {
                let found = (try? await view.evaluateJavaScript("String(\(script))")) as? String
                if found == "true" {
                    return view
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Picks a tab of the Artifacts library as a tap on it does.
    private func chooseTab(_ tab: AppLibraryTab) throws {
        let tabs = try XCTUnwrap(window?.descendants(of: UISegmentedControl.self).first)
        let titles = (0..<tabs.numberOfSegments).map { tabs.titleForSegment(at: $0) }
        tabs.selectedSegmentIndex = try XCTUnwrap(titles.firstIndex(of: tab.title), "\(titles)")
        tabs.sendActions(for: .valueChanged)
    }

    /// What the screen reads, once it shows the words waited for or the wait is over.
    private func screenWords(showing expected: String) async throws -> String {
        try await recognizedText(in: try XCTUnwrap(window), showing: expected)
    }

    /// Keeps a picture of the screen once fades and WebKit's drawing have settled.
    private func picture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(600))
        attachPicture(of: window, named: name)
    }

    private var webViews: [WKWebView] {
        window?.descendants(of: WKWebView.self) ?? []
    }

    /// The shell's stack of pages, which the back button pops.
    private var navigationStack: UINavigationController? {
        var pending = [window?.rootViewController].compactMap { $0 }
        while let next = pending.popLast() {
            if let stack = next as? UINavigationController {
                return stack
            }
            pending += next.children
        }
        return nil
    }

    private var navigationTitle: String? {
        window?.descendants(of: UINavigationBar.self).first?.topItem?.title
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        guard let window else { return false }
        return await layoutSettles(window, within: .seconds(8), until: condition)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
