import Observation
import SwiftUI
import UIKit
import WebKit

/// Hosts one sidebar MCP App in a web view running the desktop's AppBridge
/// (`mcp-app-host.html`). The app's tool calls reach its own server through
/// Jaz, which holds the authenticated MCP session, so the sandboxed app never
/// sees a token.
@MainActor
@Observable
final class MCPAppHost {
    enum Phase: Equatable {
        case loading
        case ready
        case unsupported
        case failed(String)
    }

    let entry: MCPEntrypoint
    private(set) var phase: Phase = .loading

    let webView: WKWebView
    @ObservationIgnored var openURL: (URL) -> Void = { _ in }
    @ObservationIgnored var openDeepLink: (MCPAppDeepLink) -> Void = { _ in }
    private let connection: ConnectionStore
    private let delegate: MCPAppWebDelegate
    private let documentURL: URL?
    @ObservationIgnored private var pageLoaded = false
    @ObservationIgnored private var openedHTML: String?
    @ObservationIgnored private var hostContext = "{}"
    @ObservationIgnored private var pendingDeepLink: String?

    init(entry: MCPEntrypoint, connection: ConnectionStore) {
        self.entry = entry
        self.connection = connection
        let delegate = MCPAppWebDelegate()
        self.delegate = delegate
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(delegate, contentWorld: .page, name: "jazApp")
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        documentURL = Bundle.main.url(forResource: "mcp-app-host", withExtension: "html")
        delegate.owner = self
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate
        guard let documentURL else {
            phase = .failed("The app host is missing from this build.")
            return
        }
        webView.loadFileURL(documentURL, allowingReadAccessTo: documentURL)
    }

    /// Opens the app, or reopens it when its server publishes a new version;
    /// unchanged HTML keeps the running app as it is. A load cancelled by
    /// leaving the screen is not a failure.
    func activate() async {
        guard documentURL != nil, let repository = connection.repository else { return }
        do {
            let html = try await repository.mcpAppHTML(serverID: entry.serverID, tool: entry.tool)
            let running = phase == .ready || phase == .loading
            if html == openedHTML && running {
                return
            }
            open(html: html)
        } catch {
            if openedHTML == nil && !Task.isCancelled {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func retry() async {
        openedHTML = nil
        phase = .loading
        await activate()
    }

    /// Themes the app and reports its insets; a running app updates in place.
    func setEnvironment(colorScheme: ColorScheme, bottomInset: CGFloat) {
        updateHostContext(Self.hostContext(colorScheme: colorScheme, bottomInset: bottomInset))
    }

    /// Delivers an app-relative path, now if the app is running or once it is.
    func deepLink(_ path: String) {
        guard phase == .ready else {
            pendingDeepLink = path
            return
        }
        evaluate("window.jazAppHost?.deepLink(path)", arguments: ["path": path])
    }

    func close() {
        evaluate("window.jazAppHost?.close()")
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        delegate.owner = nil
    }

    private func open(html: String) {
        openedHTML = html
        phase = .loading
        guard pageLoaded else { return }
        evaluate(
            "window.jazAppHost.open({ title, tool, html, hostContext: JSON.parse(hostContext) })",
            arguments: ["title": entry.title, "tool": entry.tool, "html": html, "hostContext": hostContext]
        )
    }

    // Structured values cross as JSON: the WebKit bridge turns Swift booleans
    // into numbers, which the app's schema rejects.
    private func updateHostContext(_ context: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: context, options: [.sortedKeys]) else { return }
        let json = String(decoding: data, as: UTF8.self)
        guard json != hostContext else { return }
        hostContext = json
        evaluate("window.jazAppHost?.setHostContext(JSON.parse(hostContext))", arguments: ["hostContext": json])
    }

    private func evaluate(_ script: String, arguments: [String: Any] = [:]) {
        guard pageLoaded else { return }
        // Return a serializable result: the Swift WebKit bridge can throw when a
        // call evaluates to JavaScript undefined.
        webView.callAsyncJavaScript("\(script)\nreturn null", arguments: arguments, in: nil, in: .page) { _ in }
    }

    // MARK: - Messages from the host page

    fileprivate func receive(_ message: WKScriptMessage) async -> (String?, String?) {
        guard message.frameInfo.isMainFrame,
              message.webView === webView,
              message.frameInfo.request.url == documentURL,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return (nil, "Message rejected") }
        switch type {
        case "loaded":
            pageLoaded = true
            if let openedHTML {
                open(html: openedHTML)
            }
        case "callTool":
            guard let request = body["request"] as? String else { return (nil, "Invalid tool call") }
            return await callTool(request)
        case "openLink":
            if let raw = body["url"] as? String, let url = URL(string: raw) {
                followLink(url)
            }
        case "ready":
            phase = .ready
            if let path = pendingDeepLink {
                pendingDeepLink = nil
                deepLink(path)
            }
        case "unsupported":
            phase = .unsupported
        default:
            break
        }
        return (nil, nil)
    }

    private func callTool(_ request: String) async -> (String?, String?) {
        guard let repository = connection.repository else {
            return (nil, APIError.missingRepository.localizedDescription)
        }
        do {
            let result = try await repository.callMCPAppTool(serverID: entry.serverID, request: Data(request.utf8))
            return (String(decoding: result, as: UTF8.self), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// A deep link to one of the server's sidebar apps opens that app at the
    /// linked page; web and mail links open outside the app.
    fileprivate func followLink(_ url: URL) {
        if let target = MCPAppDeepLink(url) {
            openDeepLink(target)
            return
        }
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        openURL(url)
    }

    fileprivate func allowsNavigation(_ action: WKNavigationAction) -> Bool {
        guard let url = action.request.url else { return false }
        if action.targetFrame?.isMainFrame == true {
            return url == documentURL
        }
        // The app's own frame loads only its srcdoc document.
        return url.absoluteString == "about:srcdoc" || url.absoluteString == "about:blank"
    }

    fileprivate func pageTerminated() {
        pageLoaded = false
        guard let documentURL else { return }
        phase = .loading
        webView.loadFileURL(documentURL, allowingReadAccessTo: documentURL)
    }

    // MARK: - Host context

    /// MCP Apps theme through the spec's standard style keys, each fed by the
    /// Jaz token playing the same role, as the desktop's host context does.
    private static func hostContext(colorScheme: ColorScheme, bottomInset: CGFloat) -> [String: Any] {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        func css(_ color: Color) -> String {
            UIColor(color).resolvedColor(with: traits).cssRGB
        }
        let panel = UIColor(JazTheme.surface).resolvedColor(with: traits)
            .mixed(with: UIColor(JazTheme.bg).resolvedColor(with: traits), amount: 0.55)
        let variables: [String: String] = [
            "--color-background-primary": css(JazTheme.bg),
            "--color-background-secondary": panel.cssRGB,
            "--color-background-tertiary": css(JazTheme.surface),
            "--color-text-primary": css(JazTheme.ink),
            "--color-text-secondary": css(JazTheme.ink2),
            "--color-text-tertiary": css(JazTheme.ink3),
            "--color-text-danger": css(JazTheme.danger),
            "--color-text-success": css(JazTheme.ok),
            "--color-text-warning": css(JazTheme.running),
            "--color-border-primary": css(JazTheme.border),
            "--color-ring-primary": css(JazTheme.primary),
            "--font-sans": "-apple-system, system-ui, sans-serif",
            "--font-mono": "ui-monospace, 'SF Mono', monospace",
            "--border-radius-md": "\(Int(JazTheme.radiusControl))px",
            "--border-radius-lg": "\(Int(JazTheme.radiusCard))px",
        ]
        return [
            "theme": colorScheme == .dark ? "dark" : "light",
            "styles": ["variables": variables],
            "displayMode": "fullscreen",
            "availableDisplayModes": ["fullscreen"],
            "platform": "mobile",
            "deviceCapabilities": ["touch": true, "hover": false],
            "safeAreaInsets": ["top": 0, "right": 0, "bottom": Int(bottomInset.rounded()), "left": 0],
            "locale": Locale.current.identifier(.bcp47),
        ]
    }
}

private extension UIColor {
    var cssRGB: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return "rgb(\(Int((red * 255).rounded())), \(Int((green * 255).rounded())), \(Int((blue * 255).rounded())))"
    }

    func mixed(with other: UIColor, amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0
        var g1: CGFloat = 0
        var b1: CGFloat = 0
        var a1: CGFloat = 0
        var r2: CGFloat = 0
        var g2: CGFloat = 0
        var b2: CGFloat = 0
        var a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: r1 + (r2 - r1) * amount,
            green: g1 + (g2 - g1) * amount,
            blue: b1 + (b2 - b1) * amount,
            alpha: 1
        )
    }
}

/// Receives the host page's messages and guards its navigation. Holding the
/// host weakly breaks the cycle through the web view's configuration.
@MainActor
private final class MCPAppWebDelegate: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    weak var owner: MCPAppHost?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let owner else { return (nil, "The app host closed") }
        let (reply, error) = await owner.receive(message)
        return (reply, error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        owner?.allowsNavigation(navigationAction) == true ? .allow : .cancel
    }

    // An app's new-window link opens outside the app.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            owner?.followLink(url)
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.pageTerminated()
    }
}
