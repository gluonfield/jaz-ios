import SwiftUI
import WebKit

/// Spreadsheets and Word documents are drawn by the desktop's own grid and
/// document views, bundled into `document-viewer.html`, from the file's bytes.
struct OfficeDocumentReaderView: View {
    var sessionID: String
    var reference: FileReference
    var reloadVersion = 0

    var body: some View {
        let kind = DocumentFileResolver.format(reference.path) == .word ? OfficeDocument.Kind.word : .spreadsheet
        FileBytesReader(
            sessionID: sessionID,
            path: reference.path,
            reloadVersion: reloadVersion,
            kind: kind.name,
            read: { OfficeDocument(kind: kind, data: $0.data, sheet: reference.sheet, range: reference.range) }
        ) { document, unreadable in
            OfficeDocumentPage(document: document, onUnreadable: unreadable)
        }
    }
}

/// One download of a file and where in it to open.
struct OfficeDocument {
    enum Kind: String {
        case spreadsheet
        case word

        var name: String {
            self == .word ? "document" : "spreadsheet"
        }
    }

    let id = UUID()
    var kind: Kind
    var data: Data
    var sheet: String?
    var range: String?
}

/// The viewer's page, covered until it has drawn the document it was given.
private struct OfficeDocumentPage: View {
    @Environment(\.colorScheme) private var colorScheme

    var document: OfficeDocument
    var onUnreadable: (String) -> Void

    @State private var drawn: UUID?

    var body: some View {
        ZStack {
            DocumentViewerWebView(
                document: document,
                themeCSS: ArtifactDocumentBuilder.themeCSS(colorScheme: colorScheme),
                onDrawn: { drawn = $0 },
                onUnreadable: onUnreadable
            )
            .opacity(drawn == document.id ? 1 : 0)
            .accessibilityIdentifier("document-office")
            if drawn != document.id {
                ProgressView("Loading \(document.kind.name)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DocumentViewerWebView: UIViewRepresentable {
    var document: OfficeDocument
    var themeCSS: String
    /// The document the page has finished drawing.
    var onDrawn: (UUID) -> Void
    var onUnreadable: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "jazViewer")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        context.coordinator.webView = webView
        if let page = context.coordinator.pageURL {
            webView.loadFileURL(page, allowingReadAccessTo: page)
        } else {
            Task { @MainActor in onUnreadable("The document viewer is missing from this build.") }
        }
        update(context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(context.coordinator)
    }

    private func update(_ coordinator: Coordinator) {
        coordinator.onDrawn = onDrawn
        coordinator.onUnreadable = onUnreadable
        coordinator.show(document, themeCSS: themeCSS)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazViewer")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let pageURL = Bundle.main.url(forResource: "document-viewer", withExtension: "html")
        var onDrawn: (UUID) -> Void = { _ in }
        var onUnreadable: (String) -> Void = { _ in }
        weak var webView: WKWebView?
        private var ready = false
        private var document: OfficeDocument?
        private var themeCSS = ""
        private var shownDocument: UUID?
        private var shownTheme: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let pageURL, let target = navigationAction.targetFrame else {
                decisionHandler(.cancel)
                return
            }
            let url = navigationAction.request.url
            if target.isMainFrame {
                decisionHandler(url == pageURL ? .allow : .cancel)
            } else {
                // WordFileView builds its sandboxed iframe from an inline srcdoc.
                let inlineDocument = url?.absoluteString == "about:srcdoc" &&
                    navigationAction.sourceFrame.isMainFrame &&
                    navigationAction.sourceFrame.request.url == pageURL
                decisionHandler(inlineDocument ? .allow : .cancel)
            }
        }

        /// Themes the page and opens the document once the page can take them.
        func show(_ document: OfficeDocument, themeCSS: String) {
            self.document = document
            self.themeCSS = themeCSS
            guard ready, let webView else { return }
            if shownTheme != themeCSS {
                shownTheme = themeCSS
                webView.callAsyncJavaScript("window.jazViewer.theme(css)\nreturn null", arguments: ["css": themeCSS], in: nil, in: .page) { _ in }
            }
            if shownDocument != document.id {
                shownDocument = document.id
                var request = ["kind": document.kind.rawValue, "data": document.data.base64EncodedString()]
                request["sheet"] = document.sheet
                request["range"] = document.range
                webView.callAsyncJavaScript("window.jazViewer.open(request)\nreturn null", arguments: ["request": request], in: nil, in: .page) { _ in }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let pageURL,
                  message.frameInfo.request.url == pageURL,
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }
            switch type {
            case "ready":
                ready = true
                if let document {
                    show(document, themeCSS: themeCSS)
                }
            case "opened":
                if let shownDocument {
                    onDrawn(shownDocument)
                }
            case "failed":
                onUnreadable(body["message"] as? String ?? "This file could not be read.")
            default:
                break
            }
        }
    }
}
