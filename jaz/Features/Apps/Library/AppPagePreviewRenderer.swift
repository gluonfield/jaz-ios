import CryptoKit
import SwiftUI
import WebKit

/// Draws the library preview of a published page through one off-screen web
/// view, a page at a time, and keeps what it drew. The page runs as it would
/// when opened, except that nothing answers its `window.jaz`.
@MainActor
final class AppPagePreviewRenderer: NSObject, WKNavigationDelegate {
    struct Page: Equatable {
        let html: String
        let colorScheme: ColorScheme
    }

    /// The renderer is shared across workspaces. Backend ids and revisions
    /// can repeat, and inline widgets have no published app id at all.
    private struct Key: Hashable {
        let content: SHA256.Digest
        let colorScheme: ColorScheme

        init(_ page: Page) {
            content = SHA256.hash(data: Data(page.html.utf8))
            colorScheme = page.colorScheme
        }
    }

    static let shared = AppPagePreviewRenderer()

    /// The page is laid out a phone wide, then scaled down to its card.
    static let pageSize = CGSize(width: 390, height: 262)
    private static let origin = URL(string: "https://app-preview.local/")
    private static let keptPreviews = 48
    /// How long scripts and fonts from the web get to settle once the page has loaded.
    private static let settle = Duration.milliseconds(700)
    private static let patience = Duration.seconds(8)

    private var previews: [Key: UIImage] = [:]
    private var queue: Task<Void, Never>?
    private var loaded: CheckedContinuation<Bool, Never>?
    /// The load being waited for; the blank page that follows a drawing is not.
    private var loading: WKNavigation?
    private var allowsNavigation = false
    private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(origin: .zero, size: Self.pageSize), configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.navigationDelegate = self
        return view
    }()

    func cached(_ page: Page) -> UIImage? {
        previews[Key(page)]
    }

    func preview(_ page: Page) async -> UIImage? {
        let key = Key(page)
        if let preview = previews[key] {
            return preview
        }
        let previous = queue
        let job = Task { () -> UIImage? in
            await previous?.value
            guard !Task.isCancelled else { return nil }
            if let preview = self.previews[key] {
                return preview
            }
            let preview = await self.draw(page.html, colorScheme: page.colorScheme)
            if let preview {
                if self.previews.count >= Self.keptPreviews {
                    self.previews.removeAll()
                }
                self.previews[key] = preview
            }
            return preview
        }
        queue = Task { _ = await job.value }
        return await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
    }

    private func draw(_ html: String, colorScheme: ColorScheme) async -> UIImage? {
        let inset = Int(ArtifactDocumentBuilder.appPageInset(for: html))
        let document = ArtifactDocumentBuilder.document(
            for: inset > 0 ? html + "<style>body{padding:\(inset)px}</style>" : html,
            colorScheme: colorScheme,
            hostScript: AppBridgeHost.script(capabilities: [], allowedTools: [])
        )
        let timeout = Task {
            try? await Task.sleep(for: Self.patience)
            // A page still waiting on the web is drawn as far as it got.
            self.finishLoading(succeeded: true)
        }
        let ready = await withCheckedContinuation { continuation in
            loaded = continuation
            allowsNavigation = true
            loading = webView.loadHTMLString(document, baseURL: Self.origin)
        }
        timeout.cancel()
        guard ready else { return nil }
        try? await Task.sleep(for: Self.settle)
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(origin: .zero, size: Self.pageSize)
        let data = try? await webView.pdf(configuration: configuration)
        // A drawn page stops running.
        webView.loadHTMLString("", baseURL: nil)
        return data.flatMap { WebImageRasterizer.bitmap(pdf: $0, size: Self.pageSize, scale: 1.5) }
    }

    private func finishLoading(succeeded: Bool) {
        loading = nil
        loaded?.resume(returning: succeeded)
        loaded = nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // The page loads once; a preview follows no link and no redirect.
        let isPage = navigationAction.targetFrame?.isMainFrame == true && navigationAction.request.url == Self.origin
        if allowsNavigation, isPage {
            allowsNavigation = false
            decisionHandler(.allow)
        } else if navigationAction.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === loading {
            finishLoading(succeeded: true)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === loading {
            finishLoading(succeeded: false)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === loading {
            finishLoading(succeeded: false)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(succeeded: false)
    }
}
