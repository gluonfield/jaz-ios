import PDFKit
import SwiftUI

/// PDFs use the authenticated, untruncated file endpoint rather than the
/// text reader's binary metadata response.
struct PDFDocumentReaderView: View {
    @Environment(ConnectionStore.self) private var connection

    var sessionID: String
    var path: String
    var reloadVersion = 0

    @State private var document: PDFDocument?
    @State private var error: String?
    @State private var retryAttempt = 0

    var body: some View {
        Group {
            if let document {
                NativePDFView(document: document)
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
            if document != nil, let error {
                ErrorNotice(message: "Couldn’t reload this file. \(error)")
                    .padding(16)
                    .background(JazTheme.surface)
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
            guard let loaded = PDFDocument(data: data) else {
                throw PDFReadError.invalidDocument
            }
            guard !loaded.isLocked else { throw PDFReadError.passwordProtected }
            guard loaded.pageCount > 0 else { throw PDFReadError.invalidDocument }
            document = loaded
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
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

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
        }
    }
}
