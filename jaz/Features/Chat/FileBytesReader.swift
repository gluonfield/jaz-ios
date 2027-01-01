import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A file the reader draws from its own untruncated bytes, where the text
/// reader's endpoint would cut it short or answer with metadata. It downloads
/// the file, offers another try after a failure, keeps what is drawn when a
/// reload fails, and lets the person share or save the file.
struct FileBytesReader<Document, Content: View>: View {
    @Environment(ConnectionStore.self) private var connection

    var sessionID: String
    var path: String
    var reloadVersion = 0
    /// What the file is to the person: "PDF", "spreadsheet", "document".
    var kind: String
    /// Reads the downloaded file, and throws when it is not such a file.
    var read: @MainActor (SharedFile) async throws -> Document
    /// Draws the document. A drawing that finds the file unreadable only
    /// after it has started says why through its second argument.
    @ViewBuilder var content: (Document, @escaping (String) -> Void) -> Content

    @State private var loaded: Loaded?
    @State private var error: String?
    @State private var retryAttempt = 0

    private struct Loaded {
        var document: Document
        var file: SharedFile
    }

    var body: some View {
        Group {
            if let loaded {
                content(loaded.document) { reason in
                    self.loaded = nil
                    error = reason
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open \(kind)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { retryAttempt += 1 }
                }
            } else {
                ProgressView("Loading \(kind)")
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
                    .accessibilityLabel("Share \(kind)")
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
            let file = SharedFile(data: data, name: (path as NSString).lastPathComponent)
            let document = try await read(file)
            try Task.checkCancellation()
            loaded = Loaded(document: document, file: file)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

/// A file's original bytes, exported under its file name so Save to Files,
/// AirDrop and Mail keep it. A PDF is offered as one.
struct SharedFile: Transferable, Sendable {
    var data: Data
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { $0.data }
            .exportingCondition { DocumentFileResolver.isPDF($0.name) }
            .suggestedFileName { $0.name }
        DataRepresentation(exportedContentType: .data) { $0.data }
            .suggestedFileName { $0.name }
    }
}
