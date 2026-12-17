import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import jaz

/// A plugin's own page, such as Tenders, opened from the Chats menu.
@MainActor
final class PluginPageTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var defaults: UserDefaults!
    private var navigation: NavigationStore!
    private var plugins: PluginStore!
    private var window: UIWindow?
    private var tenders = ["Harbour DC3"]
    private var pageReads = 0

    private let view = """
    <main><ul id="tenders"></ul><input id="notes"></main>
    <script>
      const draw = () => {
        document.getElementById('tenders').innerHTML = window.data.items.map((item) => `<li>${item.data.project}</li>`).join('');
      };
      draw();
      window.onData(draw);
    </script>
    """

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "PluginPageTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).plugins.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        navigation = NavigationStore(defaults: defaults)
        plugins = PluginStore(connection: connection)
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/plugins":
                return (200, Data(#"{"plugins":[{"name":"notes","display_name":"Notes"},{"name":"tenders","display_name":"Tenders","page":{"view":"tenders"}}]}"#.utf8))
            case "/v1/plugins/tenders/page":
                pageReads += 1
                let items = tenders.map { ["folder": "/workspace/\($0)", "data": ["project": $0], "threads": []] as [String: Any] }
                return (200, try JSONSerialization.data(withJSONObject: ["view": view, "items": items]))
            default:
                // The new chat reads agents, projects and skills; none matter here.
                return (404, Data(#"{"error":"not found"}"#.utf8))
            }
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

    func testChatSuggestionsFollowLiveInstallationAndStartConnection() async throws {
        var installed = false
        StubBackendURLProtocol.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/plugins"):
                return (200, Data(#"""
                {"plugins":[
                  {"id":"wolfram","name":"wolfram","display_name":"Wolfram","origin":"marketplace",
                   "source":{"repository":"example/library"},"installed":\#(installed),"enabled":\#(installed)},
                  {"id":"slack","name":"slack","display_name":"Slack","origin":"builtin","installed":true,"enabled":true,
                   "auth":{"kind":"oauth","status":"available","connected":false}}
                ]}
                """#.utf8))
            case ("POST", "/v1/plugins/install"):
                installed = true
                return (200, Data(#"{"plugins":[{"name":"wolfram","display_name":"Wolfram","installed":true}]}"#.utf8))
            case ("POST", "/v1/plugins/slack/connect"):
                return (200, Data(#"{"auth_url":"https://oauth.invalid/start"}"#.utf8))
            default:
                throw URLError(.badURL)
            }
        }

        await plugins.refresh()
        let wolfram = try XCTUnwrap(plugins.catalog.first)
        XCTAssertEqual(plugins.action(for: wolfram), .install)
        let text = "jaz://plugin/wolfram\n[Slack](jaz://connect/slack)\njaz://plugin/wolfram"
        let view = MarkdownText(text: text, documentCards: true)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(JazTheme.bg)
            .environment(plugins)
            .environment(connection)
        let host = try showInWindow(view, size: CGSize(width: 393, height: 340))
        window = host.window
        host.window.overrideUserInterfaceStyle = .light
        try await Task.sleep(for: .milliseconds(400))
        let message = try recognizedText(in: host.window)
        XCTAssertTrue(message.contains("Browse more plugins"), message)
        XCTAssertTrue(message.contains("Install"), message)
        XCTAssertTrue(message.contains("Connect"), message)

        _ = try await plugins.perform(.install, on: wolfram)
        XCTAssertEqual(plugins.catalog.first?.installed, true)
        XCTAssertNil(plugins.action(for: try XCTUnwrap(plugins.catalog.first)))
        let slack = try XCTUnwrap(plugins.catalog.last)
        XCTAssertEqual(plugins.action(for: slack), .connect)
        let signIn = try await plugins.perform(.connect, on: slack)
        guard case .oauth(let url) = signIn else { return XCTFail("Expected OAuth") }
        XCTAssertEqual(url.absoluteString, "https://oauth.invalid/start")

        installed = false
        await plugins.refresh()
        XCTAssertEqual(plugins.action(for: try XCTUnwrap(plugins.catalog.first)), .install)
    }

    func testQRSignInKeepsTheOriginalSessionThroughPasswordAndClose() async throws {
        let repository = try XCTUnwrap(connection.repository)
        var closed = false
        StubBackendURLProtocol.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/plugins/telegram/connect"):
                return (200, Data(#"{"type":"qr","qr":{"session_id":"qr1","status":"pending","code":"value"}}"#.utf8))
            case ("GET", "/v1/plugins/qr/qr1/status"):
                return (200, Data(#"{"session_id":"qr1","status":"password_required"}"#.utf8))
            case ("POST", "/v1/plugins/qr/qr1/password"):
                return (200, Data(#"{"session_id":"qr1","status":"connected"}"#.utf8))
            case ("DELETE", "/v1/plugins/qr/qr1"):
                closed = true
                return (204, Data())
            default:
                throw URLError(.badURL)
            }
        }
        guard case .qr(let qr) = try await repository.connectPlugin("telegram") else { return XCTFail("Expected QR sign-in") }
        let initial = try await qr.poll()
        XCTAssertEqual(initial.status, "password_required")
        let result = try await qr.submit("fixture")
        XCTAssertEqual(result.status, "connected")
        await qr.close()
        XCTAssertTrue(closed)
    }

    func testTheMenuListsOnlyPluginsWithAPageAndALinkOpensOne() async throws {
        await plugins.refresh()
        XCTAssertEqual(plugins.pages.map(\.displayName), ["Tenders"])

        let link = try XCTUnwrap(JazDeepLink.parse(try XCTUnwrap(URL(string: "jaz://plugins/tenders"))))
        navigation.open(link)
        XCTAssertEqual(navigation.route, .plugin("tenders"))
    }

    func testAPageDrawsItsTendersAndFollowsThemWithoutReloading() async throws {
        let web = try await openTenders()
        let drawn = await web.reads("Harbour DC3")
        XCTAssertTrue(drawn)
        let title = window?.descendants(of: UINavigationBar.self).first?.topItem?.title
        XCTAssertEqual(title, "Tenders", "The page is named as its plugin is")
        _ = try await web.evaluateJavaScript("document.getElementById('notes').value = 'ask about dampers'; 0")

        tenders.append("Quay DC1")
        let followed = await web.reads("Harbour DC3 Quay DC1")
        XCTAssertTrue(followed, "A tender started elsewhere appears while the page is open")
        let typed = try await web.evaluateJavaScript("document.getElementById('notes').value") as? String
        XCTAssertEqual(typed, "ask about dampers", "Following the tenders never reloads the page")
    }

    func testAPagesPromptAndFilesWaitInANewChatAndAThreadLinkOpensTheThread() async throws {
        let web = try await openTenders()
        _ = await web.reads("Harbour DC3")
        _ = try await web.evaluateJavaScript("window.sendPrompt('Draft the query sheet for this tender.', [new File(['pack'], 'enquiry.txt', { type: 'text/plain' })]); 0")
        let opened = await settle { self.navigation.route == .newChat(projectPath: nil) }
        XCTAssertTrue(opened, "The page's prompt opens a new chat")
        var composer = ""
        for _ in 0..<40 where !composer.contains("enquiry.txt") || !composer.contains("Draft the query sheet") {
            try await Task.sleep(for: .milliseconds(250))
            composer = try recognizedText(in: try XCTUnwrap(window))
        }
        XCTAssertTrue(composer.contains("Draft the query sheet for this tender."), composer)
        XCTAssertTrue(composer.contains("enquiry.txt"), "The picked file is attached to the draft: \(composer)")
        XCTAssertNil(navigation.newChatDraft, "A draft is handed over once")

        navigation.showPlugin("tenders")
        let returned = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(returned)
        let page = try XCTUnwrap(webViews.first)
        _ = await page.reads("Harbour DC3")
        _ = try await page.evaluateJavaScript("window.openLink('/sessions/20261120T101500-a1b2c3d4'); 0")
        let thread = await settle { self.navigation.route == .session("20261120T101500-a1b2c3d4") }
        XCTAssertTrue(thread, "A tender's thread opens from its row")
    }

    private func openTenders() async throws -> WKWebView {
        await plugins.refresh()
        navigation.showPlugin("tenders")
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let view = Detail(refreshEvery: .milliseconds(200))
            .environment(connection)
            .environment(ProjectStore(connection: connection, cache: InMemoryThreadCache()))
            .environment(CloudWorkspaceStore(connection: connection))
            .environment(plugins)
            .environment(navigation)
            .environment(AppPreferences(defaults: defaults))
            .environment(sessions)
            .environment(sessions.uploads)
            .environment(WorkspaceFileStore(connection: connection))
            .environment(SkillCatalogStore(connection: connection))
            .environment(ToastStore())
        window = try showInWindow(view, size: CGSize(width: 393, height: 852)).window
        window?.overrideUserInterfaceStyle = .light
        let appeared = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(appeared, "The page opens once it is read")
        return try XCTUnwrap(webViews.first)
    }

    /// The routes a plugin's page moves between, shown as the app's shell
    /// shows them.
    private struct Detail: View {
        @Environment(NavigationStore.self) private var navigation
        var refreshEvery: Duration

        var body: some View {
            NavigationStack {
                switch navigation.route {
                case let .plugin(name):
                    PluginPageView(name: name, refreshEvery: refreshEvery)
                case .newChat:
                    NewChatView(sharedPhotos: SharedPhotoDraft())
                default:
                    EmptyView()
                }
            }
        }
    }

    private var webViews: [WKWebView] {
        window?.descendants(of: WKWebView.self) ?? []
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        await layoutSettles(window!, within: .seconds(8), until: condition)
    }
}
