import AVFoundation
import WebKit

@MainActor
final class LiveVoiceWebBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    private weak var session: LiveVoiceSession?
    private var documentURL: URL?

    init(session: LiveVoiceSession) {
        self.session = session
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let handler = WeakVoiceMessageHandler()
        configuration.userContentController.add(handler, name: "liveVoice")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        handler.owner = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.isUserInteractionEnabled = false
        webView.isAccessibilityElement = false
        guard let url = Bundle.main.url(forResource: "live-voice", withExtension: "html") else {
            session.fail("The live voice transport is missing from this app build.")
            return
        }
        documentURL = url
        webView.loadFileURL(url, allowingReadAccessTo: url)
    }

    func command(_ name: String, value: String = "", settings: LiveVoiceSettings? = nil) {
        // Return a serializable result: iOS 26.5's Swift WebKit bridge can throw
        // InvalidTransition when a command evaluates to JavaScript undefined.
        webView.callAsyncJavaScript(
            "window.jazVoice?.command(command, value, settings)\nreturn null",
            arguments: ["command": name, "value": value, "settings": settings.map { ["provider": $0.provider] } ?? [:]],
            in: nil,
            in: .page
        ) { [weak self] result in
            if case .failure(let error) = result, name != "dispose" {
                self?.session?.fail(error.localizedDescription)
            }
        }
    }

    func reload() {
        guard let documentURL else { return }
        webView.loadFileURL(documentURL, allowingReadAccessTo: documentURL)
    }

    func sendText(_ text: String) async throws -> Bool {
        let accepted = try await webView.callAsyncJavaScript(
            "return window.jazVoice?.command('text', text) === true",
            arguments: ["text": text],
            contentWorld: .page
        )
        return accepted as? Bool == true
    }

    func deliver(_ message: [String: Any]) {
        webView.callAsyncJavaScript(
            "window.jazVoice?.receive(message)\nreturn null",
            arguments: ["message": message],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              message.webView === webView,
              message.frameInfo.request.url == documentURL,
              let value = message.body as? [String: Any]
        else { return }
        session?.receive(value)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.targetFrame?.isMainFrame == true && navigationAction.request.url == documentURL ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let trusted = origin.protocol == "file" && frame.isMainFrame && frame.request.url == documentURL
        let allowed = trusted && type == .microphone && AVAudioApplication.shared.recordPermission == .granted
        decisionHandler(allowed ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        session?.fail(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        session?.fail(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        session?.transportTerminated()
    }
}

@MainActor
private final class WeakVoiceMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: LiveVoiceWebBridge?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.userContentController(userContentController, didReceive: message)
    }
}
