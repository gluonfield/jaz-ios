import CoreTransferable
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// PDFs use the authenticated, untruncated file endpoint rather than the
/// text reader's binary metadata response. Once loaded, the file can be
/// shared or saved to Files under its own name.
struct PDFDocumentReaderView: View {
    @Environment(ConnectionStore.self) private var connection

    var sessionID: String
    var path: String
    var page: Int? = nil
    var reloadVersion = 0

    @State private var loaded: LoadedPDF?
    @State private var error: String?
    @State private var retryAttempt = 0

    var body: some View {
        Group {
            if let loaded {
                NativePDFView(document: loaded.document, page: page)
                    .accessibilityIdentifier("document-pdf")
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open PDF", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { retryAttempt += 1 }
                }
            } else {
                ProgressView("Loading PDF")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if loaded != nil, let error {
                ErrorNotice(message: "Couldn’t reload this file. \(error)")
                    .padding(16)
                    .background(JazTheme.surface)
            }
        }
        .toolbar {
            if let loaded {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: loaded.file, preview: SharePreview(loaded.file.name)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share PDF")
                }
            }
        }
        .task(id: [reloadVersion, retryAttempt]) {
            await load()
        }
    }

    private func load() async {
        error = nil
        do {
            guard let repository = connection.repository else { throw APIError.missingRepository }
            let data = try await repository.sessionFileData(sessionID: sessionID, path: path)
            try Task.checkCancellation()
            guard let document = PDFDocument(data: data) else {
                throw PDFReadError.invalidDocument
            }
            guard !document.isLocked else { throw PDFReadError.passwordProtected }
            guard document.pageCount > 0 else { throw PDFReadError.invalidDocument }
            loaded = LoadedPDF(document: document, file: SharedPDF(data: data, name: (path as NSString).lastPathComponent))
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct LoadedPDF {
    var document: PDFDocument
    var file: SharedPDF
}

/// A PDF's original bytes, exported under its file name so Save to Files,
/// AirDrop and Mail keep it.
struct SharedPDF: Transferable {
    var data: Data
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { $0.data }
            .suggestedFileName { $0.name }
    }
}

private enum PDFReadError: LocalizedError {
    case invalidDocument
    case passwordProtected

    var errorDescription: String? {
        switch self {
        case .invalidDocument: "This file is not a readable PDF."
        case .passwordProtected: "This PDF is password-protected."
        }
    }
}

private struct NativePDFView: UIViewRepresentable {
    var document: PDFDocument
    var page: Int?

    func makeUIView(context: Context) -> PDFPageView {
        let view = PDFPageView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        return view
    }

    func updateUIView(_ view: PDFPageView, context: Context) {
        view.display(document: document, page: page)
    }
}

/// PDFKit needs a measured viewport before it can position a target page.
private final class PDFPageView: PDFView {
    private var requestedPage: Int?
    private var pendingPage: PDFPage?

    func display(document: PDFDocument, page: Int?) {
        let changedDocument = self.document !== document
        if changedDocument {
            self.document = document
        }
        guard changedDocument || requestedPage != page else { return }
        requestedPage = page
        pendingPage = nil
        if let page, (1...document.pageCount).contains(page) {
            pendingPage = document.page(at: page - 1)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, let page = pendingPage else { return }
        pendingPage = nil
        go(to: page)
    }
}
