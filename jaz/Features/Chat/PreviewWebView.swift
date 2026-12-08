import SwiftUI
import WebKit

enum PreviewWebAction {
    case back
    case forward
    case reload
    case stop
}

struct PreviewWebCommand: Equatable {
    var id = UUID()
    var action: PreviewWebAction
}

enum PreviewURLParser {
    private static let urlPattern = #"https?://[^\s<>\]\)\}"']+"#

    static func urls(in text: String) -> [URL] {
        guard !text.isEmpty,
              let regex = try? NSRegularExpression(pattern: urlPattern)
        else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return normalized(String(text[range]))
        }
    }

    static func normalized(_ value: String) -> URL? {
        var text = value.trimmed
        guard !text.isEmpty else { return nil }
        while let last = text.last, ".,);]}".contains(last) {
            text.removeLast()
        }
        if !text.localizedCaseInsensitiveContains("://") {
            if text.hasPrefix("localhost") ||
                text.hasPrefix("127.") ||
                text.hasPrefix("[::1]") ||
                text.hasPrefix("::1") {
                text = "http://\(text)"
            } else {
                text = "https://\(text)"
            }
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host?.isEmpty == false
        else { return nil }
        return url
    }
}

struct PreviewWebView: UIViewRepresentable {
    var url: URL
    var command: PreviewWebCommand?
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var currentURL: String

    func makeCoordinator() -> Coordinator {
        Coordinator(
            loading: $loading,
            error: $error,
            canGoBack: $canGoBack,
            canGoForward: $canGoForward,
            currentURL: $currentURL
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.backgroundColor = UIColor(JazTheme.bg)
        context.coordinator.loadedURL = url
        webView.load(URLRequest(url: url))
        return webView
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    static func allowsNavigation(to url: URL?) -> Bool {
        guard let url else { return false }
        switch url.scheme?.lowercased() {
        case "http", "https":
            return url.host?.isEmpty == false
        case "about":
            return url.absoluteString == "about:blank"
        default:
            return false
        }
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            error = nil
            webView.load(URLRequest(url: url))
        }
        guard let command,
              context.coordinator.lastCommandID != command.id
        else { return }
        context.coordinator.lastCommandID = command.id
        switch command.action {
        case .back:
            if webView.canGoBack { webView.goBack() }
        case .forward:
            if webView.canGoForward { webView.goForward() }
        case .reload:
            webView.reload()
        case .stop:
            webView.stopLoading()
            loading = false
        }
        context.coordinator.syncState(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var loading: Bool
        @Binding var error: String?
        @Binding var canGoBack: Bool
        @Binding var canGoForward: Bool
        @Binding var currentURL: String

        var loadedURL: URL?
        var lastCommandID: UUID?

        init(
            loading: Binding<Bool>,
            error: Binding<String?>,
            canGoBack: Binding<Bool>,
            canGoForward: Binding<Bool>,
            currentURL: Binding<String>
        ) {
            self._loading = loading
            self._error = error
            self._canGoBack = canGoBack
            self._canGoForward = canGoForward
            self._currentURL = currentURL
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            loading = true
            error = nil
            syncState(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loading = false
            syncState(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishWithError(error, webView: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishWithError(error, webView: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard PreviewWebView.allowsNavigation(to: navigationAction.request.url) else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            decisionHandler(PreviewWebView.allowsNavigation(to: navigationResponse.response.url) ? .allow : .cancel)
        }

        func syncState(_ webView: WKWebView) {
            canGoBack = webView.canGoBack
            canGoForward = webView.canGoForward
            if let url = webView.url?.absoluteString, !url.isEmpty {
                currentURL = url
            }
        }

        private func finishWithError(_ error: Error, webView: WKWebView) {
            loading = false
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                syncState(webView)
                return
            }
            self.error = error.localizedDescription
            syncState(webView)
        }
    }
}
