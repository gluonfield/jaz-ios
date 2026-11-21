import PhotosUI
import SwiftUI

/// Where a composer takes an attachment from.
enum AttachmentSource {
    case camera
    case photos
    case files
}

/// The attachment entries of a composer's plus menu, in the order shown.
struct AttachmentSourceButtons: View {
    @Binding var source: AttachmentSource?

    var body: some View {
        Button {
            source = .camera
        } label: {
            Label("Camera", systemImage: "camera")
        }
        Button {
            source = .photos
        } label: {
            Label("Photos", systemImage: "photo")
        }
        Button {
            source = .files
        } label: {
            Label("Files", systemImage: "folder")
        }
    }
}

extension View {
    /// Presents the source asked for and adds what it returns to
    /// `attachments`. A `failure`, the composer's own included, is shown as
    /// an alert.
    func attachmentSources(
        _ source: Binding<AttachmentSource?>,
        attachments: Binding<[AttachmentUpload]>,
        failure: Binding<String?>
    ) -> some View {
        modifier(AttachmentSourcePresenter(source: source, attachments: attachments, failure: failure))
    }
}

private struct AttachmentSourcePresenter: ViewModifier {
    @Binding var source: AttachmentSource?
    @Binding var attachments: [AttachmentUpload]
    @Binding var failure: String?
    @State private var selectedPhotos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: presenting(.camera)) {
                CameraCaptureSheet { picture in
                    attachments.append(picture)
                }
            }
            .photosPicker(isPresented: presenting(.photos), selection: $selectedPhotos, matching: .images)
            .onChange(of: selectedPhotos) { _, items in
                attachPhotos(items)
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
        Task {
            do {
                attachments.append(contentsOf: try await AttachmentUploadLoader.loadPhotos(items))
            } catch {
                failure = error.localizedDescription
            }
            selectedPhotos = []
        }
    }

    private func attachFiles(_ result: Result<[URL], Error>) {
        do {
            let files = try result.get().map { try AttachmentUploadLoader.load(from: $0) }
            attachments.append(contentsOf: files)
        } catch {
            failure = error.localizedDescription
        }
    }
}
