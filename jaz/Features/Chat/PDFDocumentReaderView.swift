import PDFKit
import SwiftUI

/// PDFs are drawn by PDFKit from the file's own bytes.
struct PDFDocumentReaderView: View {
    var sessionID: String
    var path: String
    var page: Int? = nil
    var reloadVersion = 0

    var body: some View {
        FileBytesReader(sessionID: sessionID, path: path, reloadVersion: reloadVersion, kind: "PDF", read: Self.read) { document, _ in
            NativePDFView(document: document, page: page)
                .accessibilityIdentifier("document-pdf")
        }
    }

    private static func read(_ file: SharedFile) throws -> PDFDocument {
        guard let document = PDFDocument(data: file.data) else {
            throw PDFReadError.invalidDocument
        }
        guard !document.isLocked else { throw PDFReadError.passwordProtected }
        guard document.pageCount > 0 else { throw PDFReadError.invalidDocument }
        return document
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
