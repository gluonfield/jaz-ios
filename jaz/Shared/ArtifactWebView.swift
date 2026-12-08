import SwiftUI
import WebKit

/// What the thread's agent is doing, as a plugin's view hears it: asking
/// means a question to the user is open in the chat.
enum ArtifactAgentState: String, Sendable {
    case idle
    case working
    case asking
}

/// What a page draws and follows after it has loaded.
struct ArtifactLiveState: Equatable, Sendable {
    /// JSON text; nil for a page that draws no data.
    var data: String?
    var agentState = ArtifactAgentState.idle
}

/// What a page can ask of the app, as desktop's `ArtifactFrame` hears it.
struct ArtifactActions {
    /// A link as the page wrote it, which may be a path beside its data.
    var openLink: (String) -> Void = { _ in }
    var sendPrompt: (String, [AttachmentUpload]) -> Void = { _, _ in }
    /// Opens another view of the same plugin by name and title.
    var openView: (String, String) -> Void = { _, _ in }
    /// The JSON text a view saved for itself.
    var saveViewState: (String) -> Void = { _ in }
}

/// The sandboxed page of an artifact or a plugin's view. The page is built
/// from what `live` and `viewState` hold when it loads; later data and agent
/// states reach the running page without reloading it, as on desktop, so
/// what the person has typed into it stays.
struct ArtifactWebView: UIViewRepresentable {
    var code: String
    @Binding var error: String?
    var live = ArtifactLiveState()
    /// The JSON text a view saved for itself before; nil for a page that
    /// cannot save any.
    var viewState: String?
    var scrollEnabled = true
    var contentInset: CGFloat = 14
    var sandboxedNavigation = true
    /// What answers a published app's `window.jaz`; nil for a page without one.
    var appBridge: AppBridgeHost?
    var actions = ArtifactActions()
    var onHeightChange: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(error: $error)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "jazArtifact")
        if let appBridge {
            contentController.addScriptMessageHandler(appBridge, contentWorld: .page, name: AppBridgeHost.handlerName)
        }

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        context.coordinator.webView = webView
        update(webView, context: context)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(webView, context: context)
    }

    private func update(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.actions = actions
        coordinator.onHeightChange = onHeightChange
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.pinchGestureRecognizer?.isEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        let page = Coordinator.Page(
            code: code,
            colorScheme: context.environment.colorScheme,
            sandboxedNavigation: sandboxedNavigation,
            hostScript: appBridge?.script ?? ""
        )
        if coordinator.loaded != page {
            if coordinator.loaded != nil {
                error = nil
            }
            coordinator.load(page, with: live, viewState: viewState)
        }
        coordinator.follow(live)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazArtifact")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: AppBridgeHost.handlerName, contentWorld: .page)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        @Binding var error: String?
        var actions = ArtifactActions()
        var onHeightChange: (CGFloat) -> Void = { _ in }
        weak var webView: WKWebView?
        private(set) var loaded: Page?
        private var loadedBaseURL: URL?
        private var allowInitialNavigation = false
        /// What the running page holds, once it has loaded.
        private var shown: ArtifactLiveState?
        private var built = ArtifactLiveState()
        private var live = ArtifactLiveState()

        private static let artifactOrigin = URL(string: "https://artifact.local/")
        private static let widgetOrigin = URL(string: "https://widget.local/")

        /// What a page is built from, apart from its data: a change in
        /// either loads it again.
        struct Page: Equatable {
            var code: String
            var colorScheme: ColorScheme
            var sandboxedNavigation: Bool
            var hostScript = ""
        }

        init(error: Binding<String?>) {
            self._error = error
        }

        func load(_ next: Page, with state: ArtifactLiveState, viewState: String?) {
            loaded = next
            built = state
            shown = nil
            let document = ArtifactDocumentBuilder.document(
                for: next.code,
                colorScheme: next.colorScheme,
                built: state,
                viewState: viewState,
                hostScript: next.hostScript
            )
            let baseURL = next.sandboxedNavigation ? Self.widgetOrigin : Self.artifactOrigin
            loadedBaseURL = baseURL
            allowInitialNavigation = true
            webView?.loadHTMLString(document, baseURL: baseURL)
        }

        /// Brings the running page up to `live`; a page still loading catches
        /// up when it finishes.
        func follow(_ live: ArtifactLiveState) {
            self.live = live
            guard let webView, var shown else { return }
            if let data = live.data, data != shown.data {
                webView.callAsyncJavaScript(
                    "window.postMessage({ type: 'jaz:canvas-data', data: JSON.parse(data) }, '*')",
                    arguments: ["data": data],
                    in: nil,
                    in: .page
                )
                shown.data = data
            }
            if live.agentState != shown.agentState {
                webView.callAsyncJavaScript(
                    "window.postMessage({ type: 'jaz:artifact-agent-state', state }, '*')",
                    arguments: ["state": live.agentState.rawValue],
                    in: nil,
                    in: .page
                )
                shown.agentState = live.agentState
            }
            self.shown = shown
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let loadedBaseURL,
                  message.frameInfo.request.url == loadedBaseURL,
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "jaz:artifact-height":
                if let height = (body["height"] as? NSNumber)?.doubleValue {
                    onHeightChange(CGFloat(height))
                }
            case "jaz:artifact-error":
                let rawMessage = body["message"] as? String ?? "Artifact error"
                if let displayError = ArtifactDocumentBuilder.errorForDisplay(rawMessage) {
                    error = displayError
                }
            case "jaz:artifact-link":
                guard let href = (body["href"] as? String)?.trimmed, !href.isEmpty else { return }
                actions.openLink(href)
            case "jaz:artifact-open-view":
                guard let name = body["name"] as? String, let title = body["title"] as? String else { return }
                actions.openView(name, title)
            case "jaz:artifact-view-state":
                guard let state = body["state"] as? String else { return }
                actions.saveViewState(state)
            case "jaz:artifact-send-prompt":
                let text = (body["text"] as? String)?.trimmed ?? ""
                guard !text.isEmpty else { return }
                actions.sendPrompt(text, Self.attachments(from: body["files"]))
            default:
                break
            }
        }

        /// The files a page picked, read to base64 by the bridge.
        private static func attachments(from value: Any?) -> [AttachmentUpload] {
            guard let files = value as? [[String: Any]] else { return [] }
            return files.compactMap { file in
                guard let name = file["name"] as? String,
                      let encoded = file["data"] as? String,
                      let data = Data(base64Encoded: encoded)
                else { return nil }
                let type = (file["type"] as? String)?.trimmed ?? ""
                return AttachmentUpload(name: name, mimeType: type.isEmpty ? nil : type, size: data.count, data: data)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard loaded?.sandboxedNavigation != false else {
                decisionHandler(.allow)
                return
            }
            if allowInitialNavigation,
               navigationAction.navigationType == .other,
               navigationAction.targetFrame?.isMainFrame == true,
               let baseURL = loadedBaseURL,
               navigationAction.request.url == baseURL {
                allowInitialNavigation = false
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            shown = built
            follow(live)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        /// A load a newer one replaced did not fail.
        private func report(_ error: Error) {
            guard (error as? URLError)?.code != .cancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
