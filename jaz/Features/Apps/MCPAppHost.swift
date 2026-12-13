import Observation
import SwiftUI
import UIKit
import WebKit

/// Hosts one MCP App in a web view running the desktop's AppBridge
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

    enum Source {
        case sidebar(MCPEntrypoint)
        case inline(MCPAppEvent)
    }

    let entry: MCPEntrypoint
    private(set) var phase: Phase = .loading
    private(set) var height: CGFloat = 240
    private let replay: MCPAppEvent?
    private let timeout: Duration
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var loadID = UUID()

    let webView: WKWebView
    @ObservationIgnored var openURL: (URL) -> Void = { _ in }
    @ObservationIgnored var sendPrompt: ((String) -> Void)?
    @ObservationIgnored var openDeepLink: (MCPAppDeepLink) -> Void = { _ in }
    private let connection: ConnectionStore
    private let scope: String?
    private var repository: (any SessionRepository)? {
        connection.cacheScopeKey == scope ? connection.repository : nil
    }
    private let delegate: MCPAppWebDelegate
    private let documentURL: URL?
    @ObservationIgnored private var pageLoaded = false
    @ObservationIgnored private var hostContext = "{}"
    @ObservationIgnored private var pendingDeepLink: String?

    init(_ source: Source, connection: ConnectionStore, timeout: Duration = .seconds(15)) {
        switch source {
        case let .sidebar(entry):
            self.entry = entry
            replay = nil
        case let .inline(app):
            entry = app.entry
            replay = app
        }
        self.timeout = timeout
        self.connection = connection
        scope = connection.cacheScopeKey
        let delegate = MCPAppWebDelegate()
        self.delegate = delegate
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(delegate, forURLScheme: MCPAppWebDelegate.scheme)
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
        guard documentURL != nil, delegate.owner != nil else { return }
        guard let repository else {
            finish(.failed("Reconnect to load this app."))
            return
        }
        if delegate.resource == nil { startLoading() }
        let id = loadID
        do {
            let html = try await repository.mcpAppHTML(serverID: entry.serverID, tool: entry.tool)
            guard !Task.isCancelled, loadID == id, self.repository === repository else { return }
            if let current = delegate.resource {
                guard current.html != html else { return }
                startLoading()
            }
            present(html)
        } catch {
            if loadID == id && delegate.resource == nil && !Task.isCancelled {
                finish(.failed(error.localizedDescription))
            }
        }
    }

    /// Themes the app and reports its insets; a running app updates in place.
    func setEnvironment(colorScheme: ColorScheme, bottomInset: CGFloat) {
        updateHostContext(Self.hostContext(colorScheme: colorScheme, bottomInset: bottomInset, mode: replay == nil ? "fullscreen" : "inline"))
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
        clearDocument()
        sendPrompt = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        delegate.owner = nil
    }

    private func clearDocument() {
        loadID = UUID()
        watchdog?.cancel()
        if delegate.resource != nil { evaluate("window.jazAppHost?.close()") }
        delegate.resource = nil
    }

    private func startLoading() {
        clearDocument()
        phase = .loading
        height = 240
        watchdog = Task { [weak self, timeout] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { self?.finish(.failed("The app took too long to respond.")) }
        }
    }

    private func finish(_ phase: Phase) {
        clearDocument()
        self.phase = phase
    }

    private func present(_ html: String) {
        guard let url = URL(string: "\(MCPAppWebDelegate.scheme)://\(loadID.uuidString.lowercased())/widget.html") else {
            finish(.failed("Couldn’t load the app result."))
            return
        }
        delegate.resource = (url, html)
        openDocument()
    }

    private func openDocument() {
        guard pageLoaded, let resource = delegate.resource else { return }
        let payload = replay.map { JSONValue.object(["arguments": $0.arguments ?? .object([:]), "result": $0.result]) } ?? .null
        guard let json = payload.text else {
            finish(.failed("Couldn’t load the app result."))
            return
        }
        evaluate(
            "await window.jazAppHost.open({ title, tool, url, replay: JSON.parse(payload), hostContext: JSON.parse(hostContext) })",
            arguments: [
                "title": entry.title, "tool": entry.tool, "url": resource.url.absoluteString,
                "payload": json, "hostContext": hostContext
            ]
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
        if type == "loaded" {
            guard !pageLoaded else { return (nil, "Host already loaded") }
            pageLoaded = true
            openDocument()
            return (nil, nil)
        }
        guard let widget = body["widget"] as? String, widget == delegate.resource?.url.absoluteString else {
            return (nil, "This app is no longer active.")
        }
        switch type {
        case "callTool":
            guard let request = body["request"] as? String else { return (nil, "Invalid tool call") }
            return await callTool(request)
        case "message":
            guard canInteract, let sendPrompt, let text = body["text"] as? String else {
                return (nil, "This app can’t send messages.")
            }
            sendPrompt(text)
        case "openLink":
            if let raw = body["url"] as? String, let url = URL(string: raw) {
                followLink(url)
            }
        case "size":
            if replay != nil, let value = body["height"] as? Double, value.isFinite, value > 0 {
                height = min(8192, max(44, ceil(value)))
            }
        case "failed":
            finish(.failed("Some of the app’s content couldn’t load."))
        case "ready":
            guard phase == .loading else { break }
            watchdog?.cancel()
            phase = .ready
            if let path = pendingDeepLink {
                pendingDeepLink = nil
                deepLink(path)
            }
        case "unsupported":
            finish(.unsupported)
        default:
            break
        }
        return (nil, nil)
    }

    private func callTool(_ request: String) async -> (String?, String?) {
        guard let repository else {
            return (nil, APIError.missingRepository.localizedDescription)
        }
        do {
            let result = try await repository.callMCPAppTool(serverID: entry.serverID, request: Data(request.utf8))
            return (String(decoding: result, as: UTF8.self), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private var canInteract: Bool {
        phase == .ready && webView.window != nil && repository != nil
    }

    /// A deep link to one of the server's sidebar apps opens that app at the
    /// linked page; web and mail links open outside the app.
    fileprivate func followLink(_ url: URL) {
        guard canInteract else { return }
        if let target = MCPAppDeepLink(url) {
            openDeepLink(target)
            return
        }
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        openURL(url)
    }

    fileprivate func allowsNavigation(_ action: WKNavigationAction) -> Bool {
        guard let url = action.request.url else { return false }
        if action.navigationType == .linkActivated, action.sourceFrame.request.url == delegate.resource?.url {
            followLink(url)
            return false
        }
        if action.targetFrame?.isMainFrame == true {
            return action.sourceFrame.isMainFrame && url == documentURL
        }
        return action.sourceFrame.isMainFrame && (url == delegate.resource?.url || url.absoluteString == "about:blank")
    }

    fileprivate func pageTerminated() {
        pageLoaded = false
        guard let documentURL else { return }
        if let current = delegate.resource {
            startLoading()
            present(current.html)
        }
        webView.loadFileURL(documentURL, allowingReadAccessTo: documentURL)
    }

    // MARK: - Host context

    /// MCP Apps theme through the spec's standard style keys, each fed by the
    /// Jaz token playing the same role, as the desktop's host context does.
    private static func hostContext(colorScheme: ColorScheme, bottomInset: CGFloat, mode: String) -> [String: Any] {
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
            "displayMode": mode,
            "availableDisplayModes": [mode],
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
private final class MCPAppWebDelegate: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKURLSchemeHandler {
    weak var owner: MCPAppHost?
    static let scheme = "jaz-widget"
    var resource: (url: URL, html: String)?

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard owner?.webView === webView, let resource, urlSchemeTask.request.url == resource.url else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let data = Data(resource.html.utf8)
        urlSchemeTask.didReceive(URLResponse(url: resource.url, mimeType: "text/html",
                                             expectedContentLength: data.count, textEncodingName: "utf-8"))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let owner else { return (nil, "The app host closed") }
        let (reply, error) = await owner.receive(message)
        return (reply, error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        owner?.allowsNavigation(navigationAction) == true ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.pageTerminated()
    }
}
