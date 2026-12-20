import AuthenticationServices
import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// The plugin marketplace against a Local and a Cloud server: what it says is
/// connected, and signing in to a plugin from the phone.
@MainActor
final class PluginMarketplaceTests: XCTestCase {
    private var transport: URLSession!
    private var backend: PluginBackend!
    private var browser: ProviderBrowser!
    private var connection: ConnectionStore!
    private var plugins: PluginStore!
    private var window: UIWindow?

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PluginBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        browser = ProviderBrowser()
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        AccessibilityAutomation.restore()
        connection?.signOut()
        transport.invalidateAndCancel()
        PluginBackendURLProtocol.backend = nil
        StubBackendURLProtocol.handler = nil
    }

    func testAConnectedPluginThatTakesSeveralAccountsOffersAnother() async throws {
        for role in [nil, "member"] {
            try await connect(role: role)
            backend.link("ann@example.invalid", to: "gmail")
            backend.link("ann", to: "slack")
            await plugins.refresh()
            XCTAssertEqual(plugins.action(for: try plugin("gmail")), .connect, "\(role ?? "local")")
            XCTAssertNil(plugins.action(for: try plugin("slack")), "\(role ?? "local") holds one account")
        }
    }

    func testSignInReturnsThroughThePhoneAndTheServerFinishesIt() async throws {
        for role in [nil, "member"] {
            try await connect(role: role)
            await plugins.refresh()
            _ = try await plugins.perform(.connect, on: try plugin("gmail"))

            XCTAssertEqual(browser.answers.last?.status, 200, "\(role ?? "local")")
            XCTAssertEqual(browser.answers.last?.page.contains("You can close this window"), true)
            XCTAssertTrue(browser.closedByTheApp, "The sheet closes once the account is linked")
            XCTAssertEqual(try plugin("gmail").auth?.connected, true)
            XCTAssertNil(plugins.busy)
        }
    }

    func testASignInTheServerFinishesItselfClosesTheBrowser() async throws {
        try await connect(role: "member")
        await plugins.refresh()
        browser.visit = { [backend] _ in
            backend?.githubLogin = "octo"
        }
        _ = try await plugins.perform(.connect, on: try plugin("github"))
        XCTAssertTrue(browser.closedByTheApp)
        XCTAssertEqual(try plugin("github").auth?.connected, true)
    }

    func testAFailedCatalogReadLeavesTheBrowserOpen() async throws {
        try await connect(role: "member")
        await plugins.refresh()
        browser.personCloses = true
        browser.visit = { [backend, plugins] _ in
            backend?.gitHubIsDown = true
            let dropped = await settles(within: .seconds(5)) { plugins?.plugin("github") == nil }
            XCTAssertTrue(dropped)
            try await Task.sleep(for: .milliseconds(1500))
        }
        _ = try await plugins.perform(.connect, on: try plugin("github"))
        XCTAssertFalse(browser.closedByTheApp, "The person is still signing in")
    }

    func testARefusedSignInShowsTheServersWordsUntilThePersonClosesIt() async throws {
        try await connect(role: "member")
        backend.refusesSignIn = true
        browser.personCloses = true
        await plugins.refresh()
        _ = try await plugins.perform(.connect, on: try plugin("gmail"))
        XCTAssertEqual(browser.answers.last?.status, 400)
        XCTAssertEqual(browser.answers.last?.page.contains("This sign-in expired. Start again."), true)
        XCTAssertFalse(browser.closedByTheApp)
        XCTAssertEqual(plugins.action(for: try plugin("gmail")), .connect, "It can be started again")
    }

    func testSignInFinishesAfterAPasswordInAnotherApp() async throws {
        try await connect(role: nil)
        await plugins.refresh()
        browser.beforeRedirect = {
            XCTAssertEqual(reclaimSockets(), 0, "The sockets go, as they do from a suspended app")
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            try? await Task.sleep(for: .milliseconds(300))
        }
        _ = try await plugins.perform(.connect, on: try plugin("gmail"))
        XCTAssertEqual(browser.answers.last?.status, 200)
        XCTAssertEqual(try plugin("gmail").auth?.connected, true)
    }

    func testAPersonSeesOnlyWhatTheirRoleAllows() async throws {
        try await connect(role: "member")
        await plugins.refresh()
        XCTAssertNil(plugins.action(for: try plugin("wolfram")))
        XCTAssertEqual(plugins.status(of: try plugin("wolfram")), .adminRequired)
        XCTAssertEqual(plugins.action(for: try plugin("gmail")), .connect)
        XCTAssertFalse(plugins.canManage)

        try await connect(role: "viewer")
        await plugins.refresh()
        XCTAssertTrue(plugins.catalog.allSatisfy { plugins.action(for: $0) == nil })
        XCTAssertEqual(plugins.status(of: try plugin("wolfram")), .viewOnly)

        try await connect(role: "admin")
        await plugins.refresh()
        XCTAssertEqual(plugins.status(of: try plugin("wolfram")), .notConnected)
        _ = try await plugins.perform(.install, on: try plugin("wolfram"))
        XCTAssertEqual(plugins.status(of: try plugin("wolfram")), .connected)
        await plugins.refreshMarketplaces()
        XCTAssertEqual(backend.requests.map { $0.components(separatedBy: " {")[0] }, [
            "POST /v1/plugins/install", "POST /v1/plugins/sources/refresh",
        ])
    }

    func testConnectingAPluginGoesOnToTheSignInItTurnsOutToNeed() async throws {
        try await connect(role: "admin")
        backend.wolframNeedsSignIn = true
        await plugins.refresh()
        XCTAssertNil(try plugin("wolfram").auth, "Cloud does not say so before it is added")
        _ = try await plugins.perform(.install, on: try plugin("wolfram"))
        XCTAssertEqual(browser.answers.last?.status, 200)
        XCTAssertEqual(plugins.status(of: try plugin("wolfram")), .connected)
    }

    func testAConnectedPluginCanBeSwitchedOffAndDisconnected() async throws {
        try await connect(role: "admin")
        backend.installed = ["reports"]
        await plugins.refresh()
        XCTAssertEqual(plugins.status(of: try plugin("reports")), .setupRequired)
        try await plugins.setEnabled(false, try plugin("reports"))
        XCTAssertEqual(plugins.status(of: try plugin("reports")), .disabled)
        _ = try await plugins.perform(.enable, on: try plugin("reports"))
        XCTAssertNil(plugins.action(for: try plugin("reports")))
        try await plugins.remove(try plugin("reports"))
        XCTAssertEqual(plugins.status(of: try plugin("reports")), .notConnected)
        XCTAssertEqual(backend.requests, [
            #"PUT /v1/plugins/reports/enabled {"enabled":false}"#,
            #"PUT /v1/plugins/reports/enabled {"enabled":true}"#,
            "DELETE /v1/plugins/reports",
        ])
    }

    func testCloudGitHubShowsItsLoginAndDisconnectsOnlyGitHub() async throws {
        try await connect(role: "member")
        backend.githubLogin = "octo"
        await plugins.refresh()
        let github = try plugin("github")
        XCTAssertEqual(github.summary, "@octo")
        XCTAssertNil(plugins.action(for: github))
        try await plugins.disconnect(try XCTUnwrap(github.accounts.first), from: github)
        XCTAssertEqual(backend.requests, ["DELETE /v1/plugins/accounts/con_git"])
        XCTAssertEqual(plugins.action(for: try plugin("github")), .connect)
    }

    func testAPluginsPageAddsAndDisconnectsAccounts() async throws {
        try await connect(role: nil)
        backend.link("ann@example.invalid", to: "gmail")
        backend.link("bob@example.invalid", to: "gmail")
        await plugins.refresh()
        let words = try await show(path: ["gmail"], until: "Add account")
        XCTAssertTrue(words.contains("ann@example.invalid"), words)
        XCTAssertTrue(words.contains("bob@example.invalid"), words)
        XCTAssertTrue(words.contains("Connected"), words)

        let shown = try XCTUnwrap(window)
        let asked = await shown.activate("Disconnect ann@example.invalid")
        XCTAssertTrue(asked)
        XCTAssertEqual(backend.requests, [], "It asks first")
        // The question grows out of the button that asked it.
        try await Task.sleep(for: .milliseconds(800))
        let button = await shown.accessibilityFrame(of: "Disconnect")
        let center = try XCTUnwrap(button.map { CGPoint(x: $0.midX, y: $0.midY) })
        let confirmed = await SyntheticFinger.tap(center, in: shown)
        XCTAssertTrue(confirmed)
        let gone = await settles(within: .seconds(5)) { self.plugins.catalog.first?.accounts.map(\.name) == ["bob@example.invalid"] }
        XCTAssertTrue(gone)
        XCTAssertEqual(backend.requests, ["DELETE /v1/plugins/accounts/gmail-0"])
    }

    func testAChatSuggestionNamesTheConnectedAccount() async throws {
        try await connect(role: nil)
        backend.link("ann@example.invalid", to: "gmail")
        backend.link("ann", to: "slack")
        await plugins.refresh()
        let card = PluginSuggestions(ids: ["gmail", "slack", "google_calendar"])
            .padding(16)
            .frame(maxHeight: .infinity)
            .background(JazTheme.bg)
        let words = try await show(card, until: "Browse more plugins")
        XCTAssertTrue(words.contains("ann@example.invalid"), words)
        XCTAssertTrue(words.contains("Add account"), words)
        XCTAssertTrue(words.contains("Connected"), words)
        XCTAssertTrue(words.contains("Connect\n") || words.hasSuffix("Connect"), words)
    }

    func testAPluginsPageSavesTheKeyItAsksFor() async throws {
        try await connect(role: nil)
        backend.installed = ["reports"]
        await plugins.refresh()
        let words = try await show(path: ["reports"], until: "Configuration")
        XCTAssertTrue(words.contains("Setup required"), words)
        let shown = try XCTUnwrap(window)
        let field = try XCTUnwrap(shown.descendants(of: UITextField.self).first { $0.isSecureTextEntry })
        field.becomeFirstResponder()
        field.insertText("k-123")
        let saved = await shown.activate("Save")
        XCTAssertTrue(saved)
        let ready = await settles(within: .seconds(5)) { (try? self.plugins.status(of: self.plugin("reports"))) == .connected }
        XCTAssertTrue(ready)
        XCTAssertEqual(backend.requests, [#"PUT /v1/plugins/reports/config {"values":{"API_KEY":"k-123"}}"#])
        XCTAssertEqual(field.text, "", "The key does not stay on screen")
    }

    func testTheListShowsWhatIsConnectedAndAPlusForTheRest() async throws {
        try await connect(role: "admin")
        backend.link("ann@example.invalid", to: "gmail")
        backend.installed = ["reports"]
        backend.configured = ["reports"]
        await plugins.refresh()
        let words = try await show(path: [], until: "Popular")
        let connected = try XCTUnwrap(words.range(of: "Connected"), words)
        let popular = try XCTUnwrap(words.range(of: "Popular"), words)
        let top = words[connected.upperBound..<popular.lowerBound]
        XCTAssertTrue(top.contains("Gmail"), words)
        XCTAssertTrue(top.contains("ann@example.invalid"), words)
        XCTAssertTrue(top.contains("Connected"), words)
        XCTAssertTrue(top.contains("Reports"), words)
        XCTAssertFalse(top.contains("Wolfram"), words)
        let rest = words[popular.upperBound...]
        XCTAssertTrue(rest.contains("Google Calendar"), words)
        XCTAssertTrue(rest.contains("Wolfram"), words)
        XCTAssertFalse(rest.contains("Gmail"), words)
        XCTAssertFalse(words.contains("Install"), words)
        XCTAssertFalse(words.components(separatedBy: .newlines).contains("Connect"), words)

        let shown = try XCTUnwrap(window)
        let pressed = await shown.activate("Connect Wolfram")
        XCTAssertTrue(pressed)
        let added = await settles(within: .seconds(5)) { self.plugins.plugin("wolfram")?.isConnected == true }
        XCTAssertTrue(added)
    }

    func testAnInstalledPluginWithoutItsAccountIsNotUnderConnected() async throws {
        for role in [nil, "member"] {
            try await connect(role: role)
            backend.wolframNeedsSignIn = true
            backend.installed = ["wolfram"]
            await plugins.refresh()
            let words = try await show(path: [], until: "Wolfram")
            XCTAssertEqual(sectionTitles(of: "wolfram"), ["Research"], "\(role ?? "local")")
            XCTAssertFalse(words.contains("Connected"), words)

            let shown = try XCTUnwrap(window)
            let pressed = await shown.activate("Connect Wolfram")
            XCTAssertTrue(pressed)
            let linked = await settles(within: .seconds(5)) { self.sectionTitles(of: "wolfram") == ["Connected"] }
            XCTAssertTrue(linked)
        }
    }

    func testAKeyTheServerCannotHoldIsUnavailable() async throws {
        try await connect(role: "member")
        backend.installed = ["reports"]
        backend.reportsKeyIsUnsupported = true
        await plugins.refresh()
        XCTAssertEqual(plugins.status(of: try plugin("reports")), .unavailable)
        XCTAssertNil(plugins.action(for: try plugin("reports")))
        XCTAssertEqual(sectionTitles(of: "reports"), ["Analytics"])
    }

    // MARK: - Helpers

    /// Connects to a Local server, or with a role to a Cloud one.
    private func connect(role: String?) async throws {
        connection?.signOut()
        backend = PluginBackend(role: role)
        PluginBackendURLProtocol.backend = backend
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PluginMarketplaceTests.\(UUID().uuidString)"))
        let settings = BackendSettings(defaults: defaults)
        let url = "https://\(UUID().uuidString.lowercased()).marketplace.invalid"
        settings.setToken("phone-token", for: url)
        settings.upsertEndpoint(url: url, label: "Fixture", mode: role == nil ? .local : .cloud)
        connection = ConnectionStore(settings: settings, session: transport, browserAuth: browser)
        let error = await connection.connect(rawURL: url)
        XCTAssertNil(error)
        XCTAssertEqual(connection.cloudRole, role)
        plugins = PluginStore(connection: connection)
    }

    private func plugin(_ id: String) throws -> Plugin {
        try XCTUnwrap(plugins.plugin(id), id)
    }

    private func sectionTitles(of id: String) -> [String] {
        PluginSection.sections(of: plugins.catalog, matching: "").filter { $0.plugins.contains { $0.id == id } }.map(\.title)
    }

    private func show(path: [String], until expected: String) async throws -> String {
        try await show(PluginMarketplace(path: .constant(path)), until: expected)
    }

    private func show(_ view: some View, until expected: String) async throws -> String {
        let view = view
            .environment(plugins)
            .environment(connection)
            .tint(JazTheme.primary)
        let shown = try showInWindow(view, size: CGSize(width: 402, height: 874)).window
        shown.overrideUserInterfaceStyle = .light
        window = shown
        let words = try await recognizedText(in: shown, showing: expected)
        save(shown.picture(), named: name)
        return words
    }

    /// Keeps the picture for a person to look at.
    private func save(_ picture: UIImage, named name: String) {
        let attachment = XCTAttachment(image: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Takes the process's network sockets away as iOS does when it suspends an
/// app, with the kernel call it uses.
@MainActor
private func reclaimSockets() -> Int32 {
    typealias Shutdown = @convention(c) (Int32, Int32) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "pid_shutdown_sockets") else { return -1 }
    return unsafeBitCast(symbol, to: Shutdown.self)(getpid(), 2)
}

// MARK: - A person's browser

/// The sign-in sheet with a person in it: it opens the provider's page, agrees,
/// and follows the redirect as a browser does, over real HTTP. It stays open
/// until the app closes it, or the person does.
@MainActor
private final class ProviderBrowser: BrowserAuthenticating {
    struct Answer {
        var status: Int
        var page: String
    }

    var visit: ((URL) async throws -> Void)?
    var beforeRedirect: (() async -> Void)?
    var personCloses = false
    private(set) var answers: [Answer] = []
    private(set) var closedByTheApp = false

    func authenticate(_ url: URL, callbackURLScheme: String) async throws -> URL {
        closedByTheApp = false
        if let visit {
            do {
                try await visit(url)
            } catch is CancellationError {
                closedByTheApp = true
                throw CancellationError()
            }
        } else {
            try await agree(at: url)
        }
        if personCloses { throw ASWebAuthenticationSessionError(.canceledLogin) }
        do {
            try await Task.sleep(for: .seconds(20))
        } catch {
            closedByTheApp = true
            throw error
        }
        throw URLError(.timedOut)
    }

    private func agree(at url: URL) async throws {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let redirect = try XCTUnwrap(query.first { $0.name == "redirect_uri" }?.value)
        let state = try XCTUnwrap(query.first { $0.name == "state" }?.value)
        await beforeRedirect?()
        var target = try XCTUnwrap(URLComponents(string: redirect))
        target.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "4/0A+b")]
        target.percentEncodedQuery = target.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: try XCTUnwrap(target.url))
        let status = try XCTUnwrap(response as? HTTPURLResponse).statusCode
        answers.append(Answer(status: status, page: String(decoding: data, as: UTF8.self)))
    }
}

// MARK: - A server's plugins

/// A server's plugin routes, with the shapes `jaz` (no role) and `jaz-cloud`
/// (a role) answer with.
@MainActor
private final class PluginBackend {
    let role: String?
    var installed: Set<String> = []
    var disabled: Set<String> = []
    var configured: Set<String> = []
    var githubLogin: String?
    var gitHubIsDown = false
    var refusesSignIn = false
    var wolframNeedsSignIn = false
    var reportsKeyIsUnsupported = false
    private var signingIn = ""
    private(set) var requests: [String] = []
    private var accounts: [String: [String]] = [:]

    init(role: String?) {
        self.role = role
    }

    func link(_ account: String, to plugin: String) {
        accounts[plugin, default: []].append(account)
    }

    func answer(_ request: URLRequest) throws -> (Int, Data) {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer phone-token")
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let body = try request.bodyData()
        if method != "GET" {
            requests.append("\(method) \(path) \(String(decoding: body, as: UTF8.self))".trimmingCharacters(in: .whitespaces))
        }
        switch (method, path) {
        case ("GET", "/v1/plugins"):
            return (200, try JSONSerialization.data(withJSONObject: ["plugins": catalog]))
        case ("POST", "/v1/plugins/gmail/connect"), ("POST", "/v1/plugins/wolfram/connect"):
            signingIn = path.components(separatedBy: "/")[3]
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            let port = try XCTUnwrap(object?["callback_port"] as? Int)
            return (200, Data(#"{"type":"oauth","auth_url":"\#(signInPage(port: port))"}"#.utf8))
        case ("GET", callbackPath):
            return finishSignIn(request)
        case ("GET", "/v1/github/status") where gitHubIsDown:
            return (502, Data(#"{"error":"Could not load GitHub installations"}"#.utf8))
        case ("GET", "/v1/github/status") where role != nil:
            let login = githubLogin.map { #""\#($0)""# } ?? "null"
            return (200, Data(#"{"configured":true,"user_linked":\#(githubLogin != nil),"github_login":\#(login),"installations":[]}"#.utf8))
        case ("POST", "/v1/plugins/github/connect"):
            return (200, Data(#"{"auth_url":"https://github.example.invalid/login/oauth/authorize?state=s"}"#.utf8))
        case ("GET", "/v1/connectors"):
            return (200, Data(#"{"connectors":[{"id":"con_mail","server_id":"gmail"},{"id":"con_git","server_id":"github"}]}"#.utf8))
        case ("DELETE", "/v1/plugins/accounts/con_git"):
            githubLogin = nil
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("DELETE", "/v1/plugins/accounts/gmail-0"):
            accounts["gmail"]?.removeFirst()
            return (204, Data())
        case ("PUT", "/v1/plugins/reports/config"):
            configured.insert("reports")
            return (200, Data("{}".utf8))
        case ("PUT", "/v1/plugins/reports/enabled"):
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Bool]
            disabled = object?["enabled"] == true ? [] : ["reports"]
            return (200, Data("{}".utf8))
        case ("POST", "/v1/plugins/install"):
            let object = try JSONSerialization.jsonObject(with: body) as? [String: String]
            installed.insert(try XCTUnwrap(object?["plugin_id"]))
            return (200, try JSONSerialization.data(withJSONObject: ["plugins": catalog]))
        case ("DELETE", "/v1/plugins/reports"):
            installed.remove("reports")
            return role == nil ? (204, Data()) : (200, Data("{}".utf8))
        case ("POST", "/v1/plugins/sources/refresh"):
            return (200, Data(#"{"plugins":[]}"#.utf8))
        default:
            return (404, Data(#"{"error":"not found"}"#.utf8))
        }
    }

    private var callbackPath: String {
        role == nil ? "/v1/plugins/oauth/callback" : "/v1/connectors/oauth/callback"
    }

    /// Google's page, which returns to the phone. Cloud's own callback hands
    /// the browser there, so the phone hears the same request either way.
    private func signInPage(port: Int) -> String {
        "https://accounts.example.invalid/o/oauth2/v2/auth?state=s1&redirect_uri=http%3A%2F%2F127.0.0.1%3A\(port)\(callbackPath.replacingOccurrences(of: "/", with: "%2F"))"
    }

    private func finishSignIn(_ request: URLRequest) -> (Int, Data) {
        XCTAssertEqual(request.url?.query(percentEncoded: true), "state=s1&code=4/0A%2Bb")
        if refusesSignIn {
            return (400, Data("<html><body>This sign-in expired. Start again.</body></html>".utf8))
        }
        link("ann@example.invalid", to: signingIn)
        return (200, Data("<html><body>Gmail connected. You can close this window.</body></html>".utf8))
    }

    private var catalog: [[String: Any]] {
        var wolfram: [String: Any] = [
            "id": "wolfram", "name": "wolfram", "display_name": "Wolfram", "origin": "marketplace",
            "description": "Computation and maths", "category": "research",
            "installed": installed.contains("wolfram"), "enabled": installed.contains("wolfram"),
            "source": ["id": "official", "repository": "example/library", "update_available": false],
        ]
        if wolframNeedsSignIn && installed.contains("wolfram") {
            wolfram["auth"] = auth("wolfram", kind: "mcp_oauth", multiAccount: false)
        }
        var reports: [String: Any] = [
            "id": "reports", "name": "reports", "display_name": "Reports", "origin": "marketplace",
            "description": "Weekly numbers from the warehouse", "category": "analytics",
            "installed": installed.contains("reports"), "enabled": !disabled.contains("reports") && installed.contains("reports"),
            "source": ["id": "official", "repository": "example/library", "update_available": false],
        ]
        if reportsKeyIsUnsupported {
            reports["auth"] = [
                "kind": "api_key", "status": "unavailable", "connected": false,
                "reason": "This plugin's credentials can't be set up in Jaz Cloud.",
            ]
        } else {
            reports["config_variables"] = [["name": "API_KEY", "description": "From the warehouse", "required": true, "secret": true]]
            reports["config_set"] = ["API_KEY": configured.contains("reports")]
        }
        return [
            builtin("gmail", "Gmail", kind: "oauth", multiAccount: true),
            builtin("google_calendar", "Google Calendar", kind: "oauth", multiAccount: true),
            builtin("slack", "Slack", kind: "oauth", multiAccount: false),
            reports,
            wolfram,
        ]
    }

    private func builtin(_ id: String, _ name: String, kind: String, multiAccount: Bool) -> [String: Any] {
        [
            "id": id, "name": id, "display_name": name, "origin": "builtin", "description": "\(name) for Jaz",
            "installed": true, "enabled": true, "auth": auth(id, kind: kind, multiAccount: multiAccount),
        ]
    }

    private func auth(_ id: String, kind: String, multiAccount: Bool) -> [String: Any] {
        let linked = accounts[id] ?? []
        var auth: [String: Any] = ["kind": kind, "connected": !linked.isEmpty]
        auth["status"] = role != nil && !linked.isEmpty ? "connected" : "available"
        if multiAccount { auth["multi_account"] = true }
        if !linked.isEmpty {
            auth["accounts"] = linked.enumerated().map { index, account in
                role == nil
                    ? ["id": "\(id)-\(index)", "provider": id, "account_id": account, "account_name": "Ann", "alias": account, "scopes": ["read"]]
                    : ["id": "\(id)-\(index)", "provider": id, "alias": account, "status": "connected"] as [String: Any]
            }
        }
        return auth
    }
}

private final class PluginBackendURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor static var backend: PluginBackend?

    @MainActor
    override class func responseHeaders(to request: URLRequest) -> [String: String] {
        let page = request.url?.path.hasSuffix("/oauth/callback") == true
        return ["Content-Type": page ? "text/html; charset=utf-8" : "application/json"]
    }

    @MainActor
    override class func response(to request: URLRequest) async throws -> (Int, Data) {
        let backend = try XCTUnwrap(backend)
        switch request.url?.path {
        case "/.well-known/jaz-server" where backend.role != nil:
            return (200, Data(#"{"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"github":true}}"#.utf8))
        case "/v1/auth/me":
            return (200, Data(#"{"ok":true,"user_id":"u1","org_id":"o1","role":"\#(backend.role ?? "")"}"#.utf8))
        case "/.well-known/jaz-server", "/health", "/v1/auth/check", "/v1/auth/logout":
            return try await super.response(to: request)
        default:
            return try backend.answer(request)
        }
    }
}
