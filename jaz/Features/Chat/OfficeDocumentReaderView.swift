import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Spreadsheets and Word documents are drawn by the desktop's own grid and
/// document views, bundled into `document-viewer.html`, from the file's
/// untruncated bytes. Once loaded, the file can be shared or saved to Files
/// under its own name.
struct OfficeDocumentReaderView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.colorScheme) private var colorScheme

    var sessionID: String
    var reference: FileReference
    var reloadVersion = 0

    @State private var document: OfficeDocument?
    @State private var phase = DocumentViewerPhase.loading
    @State private var error: String?
    @State private var retryAttempt = 0

    private var isWord: Bool {
        DocumentFileResolver.isWord(reference.path)
    }

    private var opened: Bool {
        document != nil && phase == .opened
    }

    var body: some View {
        ZStack {
            if let document {
                DocumentViewerWebView(
                    document: document,
                    themeCSS: ArtifactDocumentBuilder.themeCSS(colorScheme: colorScheme),
                    phase: $phase
                )
                .opacity(opened ? 1 : 0)
                .accessibilityIdentifier("document-office")
            }
            if let failure, !opened {
                ContentUnavailableView {
                    Label("Couldn’t open file", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try again") { retryAttempt += 1 }
                }
            } else if !opened {
                ProgressView(isWord ? "Loading document" : "Loading spreadsheet")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if opened, let error {
                ErrorNotice(message: "Couldn’t reload this file. \(error)")
                    .padding(16)
                    .background(JazTheme.surface)
            }
        }
        .toolbar {
            if let document, opened {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: document.file, preview: SharePreview(document.file.name)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share file")
                }
            }
        }
        .task(id: [reloadVersion, retryAttempt]) {
            await load()
        }
    }

    /// Why nothing is shown: the download failed, or the file could not be read.
    private var failure: String? {
        if case let .failed(message) = phase {
            return message
        }
        return error
    }

    private func load() async {
        error = nil
        do {
            guard let repository = connection.repository else { throw APIError.missingRepository }
            let data = try await repository.sessionFileData(sessionID: sessionID, path: reference.path)
            try Task.checkCancellation()
            phase = .loading
            document = OfficeDocument(
                kind: isWord ? .word : .spreadsheet,
                file: SharedFile(data: data, name: (reference.path as NSString).lastPathComponent),
                sheet: reference.sheet,
                range: reference.range
            )
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

enum DocumentViewerPhase: Equatable {
    case loading
    case opened
    case failed(String)
}

/// One download of a file and where in it to open.
struct OfficeDocument: Equatable {
    enum Kind: String {
        case spreadsheet
        case word
    }

    let id = UUID()
    var kind: Kind
    var file: SharedFile
    var sheet: String?
    var range: String?

    static func == (lhs: OfficeDocument, rhs: OfficeDocument) -> Bool {
        lhs.id == rhs.id
    }
}

/// A file's original bytes, exported under its file name so Save to Files,
/// AirDrop and Mail keep it.
struct SharedFile: Transferable {
    var data: Data
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .data) { $0.data }
            .suggestedFileName { $0.name }
    }
}

private struct DocumentViewerWebView: UIViewRepresentable {
    var document: OfficeDocument
    var themeCSS: String
    @Binding var phase: DocumentViewerPhase

    func makeCoordinator() -> Coordinator {
        Coordinator(phase: $phase)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "jazViewer")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        context.coordinator.webView = webView
        if let page = Bundle.main.url(forResource: "document-viewer", withExtension: "html") {
            webView.loadFileURL(page, allowingReadAccessTo: page)
        } else {
            phase = .failed("The document viewer is missing from this build.")
        }
        context.coordinator.show(document, themeCSS: themeCSS)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.show(document, themeCSS: themeCSS)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazViewer")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        @Binding var phase: DocumentViewerPhase
        weak var webView: WKWebView?
        private var ready = false
        private var document: OfficeDocument?
        private var themeCSS = ""
        private var shownDocument: UUID?
        private var shownTheme: String?

        init(phase: Binding<DocumentViewerPhase>) {
            self._phase = phase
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
                var request = ["kind": document.kind.rawValue, "data": document.file.data.base64EncodedString()]
                request["sheet"] = document.sheet
                request["range"] = document.range
                webView.callAsyncJavaScript("window.jazViewer.open(request)\nreturn null", arguments: ["request": request], in: nil, in: .page) { _ in }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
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
                phase = .opened
            case "failed":
                phase = .failed(body["message"] as? String ?? "This file could not be read.")
            default:
                break
            }
        }
    }
}
