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

/// The sandboxed page of an artifact or a plugin's view. `document` holds
/// what the page starts with (`built`); later data and agent states reach the
/// running page without reloading it, as on desktop.
struct ArtifactWebView: UIViewRepresentable {
    var document: String
    @Binding var error: String?
    var built = ArtifactLiveState()
    var live = ArtifactLiveState()
    var scrollEnabled = true
    var contentInset: CGFloat = 14
    var actions = ArtifactActions()
    var onHeightChange: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(error: $error)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "jazArtifact")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        context.coordinator.webView = webView
        update(webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(webView, coordinator: context.coordinator)
    }

    private func update(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.actions = actions
        coordinator.onHeightChange = onHeightChange
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        if coordinator.loadedDocument != document {
            if coordinator.loadedDocument != nil {
                error = nil
            }
            coordinator.load(document, built: built)
        }
        coordinator.follow(live)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazArtifact")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        @Binding var error: String?
        var actions = ArtifactActions()
        var onHeightChange: (CGFloat) -> Void = { _ in }
        weak var webView: WKWebView?
        private(set) var loadedDocument: String?
        /// What the page holds, once it has loaded.
        private var page: ArtifactLiveState?
        private var built = ArtifactLiveState()
        private var live = ArtifactLiveState()

        init(error: Binding<String?>) {
            self._error = error
        }

        func load(_ document: String, built: ArtifactLiveState) {
            loadedDocument = document
            self.built = built
            page = nil
            webView?.loadHTMLString(document, baseURL: URL(string: "https://artifact.local/"))
        }

        /// Brings the running page up to `live`; a page still loading catches
        /// up when it finishes.
        func follow(_ live: ArtifactLiveState) {
            self.live = live
            guard let webView, var page else { return }
            if let data = live.data, data != page.data {
                webView.callAsyncJavaScript(
                    "window.postMessage({ type: 'jaz:canvas-data', data: JSON.parse(data) }, '*')",
                    arguments: ["data": data],
                    in: nil,
                    in: .page
                )
                page.data = data
            }
            if live.agentState != page.agentState {
                webView.callAsyncJavaScript(
                    "window.postMessage({ type: 'jaz:artifact-agent-state', state }, '*')",
                    arguments: ["state": live.agentState.rawValue],
                    in: nil,
                    in: .page
                )
                page.agentState = live.agentState
            }
            self.page = page
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "jaz:artifact-height":
                if let height = (body["height"] as? NSNumber)?.doubleValue {
                    onHeightChange(CGFloat(height))
                }
            case "jaz:artifact-error":
                error = body["message"] as? String ?? "Artifact error"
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            page = built
            follow(live)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }
    }
}
