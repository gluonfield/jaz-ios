import SwiftUI
import WebKit
import XCTest
@testable import jaz

@MainActor
final class WebViewSecurityTests: XCTestCase {
    func testArtifactsBlockNavigation() async throws {
        let view = ArtifactWebView(code: "<p>Trusted artifact</p>", error: .constant(nil))
        let (window, _) = try showInWindow(view, size: CGSize(width: 390, height: 650))
        defer { window.isHidden = true }
        let web = try await findWebView(in: window)
        let loaded = await web.reads("Trusted artifact")
        XCTAssertTrue(loaded)

        _ = try await web.evaluateJavaScript("location.assign('about:blank'); 0")
        let stayed = await settles { web.url?.absoluteString == "https://widget.local/" && !web.isLoading }
        XCTAssertTrue(stayed)
        let stillDrawn = await web.reads("Trusted artifact")
        XCTAssertTrue(stillDrawn)
    }

    func testArtifactBridgeRequiresExactMainFrameURL() async throws {
        var prompts: [String] = []
        let view = ArtifactWebView(
            code: "<p>Trusted artifact</p>",
            error: .constant(nil),
            actions: ArtifactActions(sendPrompt: { text, _ in prompts.append(text) })
        )
        let (window, _) = try showInWindow(view, size: CGSize(width: 390, height: 650))
        defer { window.isHidden = true }
        let web = try await findWebView(in: window)
        let loaded = await web.reads("Trusted artifact")
        XCTAssertTrue(loaded)
        let post = "window.webkit.messageHandlers.jazArtifact.postMessage({type: 'jaz:artifact-send-prompt', text: document.body.innerText}); 0"
        _ = try await web.evaluateJavaScript(post)
        let received = await settles { prompts == ["Trusted artifact"] }
        XCTAssertTrue(received)

        // Disable navigation policy here to exercise the bridge's own gate.
        web.navigationDelegate = nil
        for address in ["https://widget.local/other", "https://foreign.invalid/"] {
            let url = try XCTUnwrap(URL(string: address))
            web.loadHTMLString("<p>Other document</p>", baseURL: url)
            let otherLoaded = await web.reads("Other document")
            XCTAssertTrue(otherLoaded)
            XCTAssertEqual(web.url, url)
            _ = try await web.evaluateJavaScript(post)
            let ignored = await settles { prompts == ["Trusted artifact"] }
            XCTAssertTrue(ignored, address)
        }
    }

    func testPreviewAllowsOnlyWebSchemesAndBlankDocument() throws {
        for address in ["http://localhost:3000/", "https://example.com/", "about:blank"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertTrue(PreviewWebView.allowsNavigation(to: url), address)
        }
        for address in ["file:///tmp/test.html", "jaz://plugins/test", "data:text/plain,test", "about:srcdoc", "about:blank?query"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(PreviewWebView.allowsNavigation(to: url), address)
        }
        XCTAssertFalse(PreviewWebView.allowsNavigation(to: nil))
    }

    func testPreviewDropsItsEphemeralWebViewOnSignOut() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let suite = "WebViewSecurityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let endpoint = "https://\(UUID().uuidString).preview.invalid"
        let error = await connection.connect(rawURL: endpoint, bearerToken: "test-token")
        XCTAssertNil(error)

        let window = try showPreview(connection)
        defer { window.isHidden = true }
        let web = try await findWebView(in: window)
        let loaded = await settles { web.url?.absoluteString == "about:blank" && !web.isLoading }
        XCTAssertTrue(loaded)
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        _ = try await web.evaluateJavaScript("location.assign('data:text/plain,blocked'); 0")
        let stayed = await settles { web.url?.absoluteString == "about:blank" && !web.isLoading }
        XCTAssertTrue(stayed)

        await connection.signOut().value
        let removed = await layoutSettles(window) { window.descendants(of: WKWebView.self).isEmpty }
        XCTAssertTrue(removed)
    }

    func testPreviewDiscardsItsInitialURLWhenTheAccountChangesOnTheSameServer() async throws {
        let suite = "WebViewSecurityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults))
        let endpoint = "https://account.preview.invalid"
        func activate(user: String) {
            connection.activate(
                target: endpoint,
                token: "",
                refreshToken: nil,
                mode: .cloud,
                label: nil,
                profile: CloudProfile(userID: user, orgID: "org"),
                capabilities: nil,
                resourceTicket: nil
            )
        }
        activate(user: "first")
        let revision = connection.connectionRevision
        let window = try showPreview(connection)
        defer { window.isHidden = true }
        let web = try await findWebView(in: window)
        let loaded = await settles { web.url?.absoluteString == "about:blank" && !web.isLoading }
        XCTAssertTrue(loaded)

        activate(user: "second")
        XCTAssertEqual(connection.connectionRevision, revision)
        let removed = await layoutSettles(window) { window.descendants(of: WKWebView.self).isEmpty }
        XCTAssertTrue(removed, "A new account must neither keep the previous page nor reopen its URL")
    }

    private func showPreview(_ connection: ConnectionStore) throws -> UIWindow {
        let view = ThreadWebPreviewView(sessionID: "thread", initialURL: URL(string: "about:blank"))
            .environment(connection)
            .environment(SessionStore(connection: connection, cache: InMemoryThreadCache()))
            .environment(ThreadContextStore(connection: connection))
        return try showInWindow(view, size: CGSize(width: 390, height: 650)).window
    }

    private func findWebView(in window: UIWindow) async throws -> WKWebView {
        let mounted = await layoutSettles(window) { !window.descendants(of: WKWebView.self).isEmpty }
        XCTAssertTrue(mounted)
        return try XCTUnwrap(window.descendants(of: WKWebView.self).first)
    }
}
