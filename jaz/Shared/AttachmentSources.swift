import PhotosUI
import SwiftUI

/// Where a composer takes an attachment from.
enum AttachmentSource {
    case camera
    case photos
    case files
}

extension View {
    /// Presents the source asked for and hands each file it returns to
    /// `attach`, a photo as soon as it has loaded. A `failure`, the
    /// composer's own included, is shown as an alert.
    func attachmentSources(
        _ source: Binding<AttachmentSource?>,
        failure: Binding<String?>,
        importingMedia: Binding<Bool>,
        attach: @escaping (AttachmentUpload) -> Void
    ) -> some View {
        modifier(AttachmentSourcePresenter(source: source, failure: failure, importingMedia: importingMedia, attach: attach))
    }
}

private struct AttachmentSourcePresenter: ViewModifier {
    @Binding var source: AttachmentSource?
    @Binding var failure: String?
    @Binding var importingMedia: Bool
    var attach: (AttachmentUpload) -> Void
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var importTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: presenting(.camera)) {
                CameraCaptureSheet(onCapture: attach)
            }
            .photosPicker(
                isPresented: presenting(.photos),
                selection: $selectedPhotos,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .onChange(of: selectedPhotos) { _, items in
                attachPhotos(items)
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
                importingMedia = false
            }
            .fileImporter(
                isPresented: presenting(.files),
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                attachFiles(result)
            }
            .alert("Could not attach file", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) { failure = nil }
            } message: {
                Text(failure ?? "")
            }
    }

    private func presenting(_ shown: AttachmentSource) -> Binding<Bool> {
        Binding(
            get: { source == shown },
            set: { if !$0, source == shown { source = nil } }
        )
    }

    private func attachPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        selectedPhotos = []
        importTask?.cancel()
        importingMedia = true
        importTask = Task {
            var firstError: Error?
            for item in items {
                do {
                    guard let media = try await item.loadTransferable(type: PhotoLibraryUpload.self) else {
                        throw PhotoLibraryUpload.Failure.unreadable
                    }
                    try Task.checkCancellation()
                    attach(media.upload)
                } catch {
                    if Task.isCancelled { return }
                    if firstError == nil { firstError = error }
                }
            }
            guard !Task.isCancelled else { return }
            importingMedia = false
            importTask = nil
            if let firstError { failure = firstError.localizedDescription }
        }
    }

    private func attachFiles(_ result: Result<[URL], Error>) {
        do {
            try result.get().map { try AttachmentUploadLoader.load(from: $0) }.forEach(attach)
        } catch {
            failure = error.localizedDescription
        }
    }
}
