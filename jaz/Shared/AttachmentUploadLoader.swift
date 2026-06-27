import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum AttachmentUploadLoader {
    static let droppedFileTypeIdentifiers = [UTType.fileURL.identifier]

    /// Load photo-library selections (from a `PhotosPicker`) into uploads.
    /// Photos have no filename, so we synthesize one from the content type.
    static func loadPhotos(_ items: [PhotosPickerItem]) async throws -> [AttachmentUpload] {
        var attachments: [AttachmentUpload] = []
        for item in items {
            if let attachment = try await load(from: item) {
                attachments.append(attachment)
            }
        }
        return attachments
    }

    static func load(from item: PhotosPickerItem) async throws -> AttachmentUpload? {
        guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
        let type = item.supportedContentTypes.first
        let ext = type?.preferredFilenameExtension ?? "jpg"
        return AttachmentUpload(
            name: "image-\(UUID().uuidString.prefix(8)).\(ext)",
            mimeType: type?.preferredMIMEType ?? "image/jpeg",
            size: data.count,
            data: data
        )
    }

    static func load(from url: URL) throws -> AttachmentUpload {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let values = try url.resourceValues(forKeys: [.nameKey, .fileSizeKey, .contentTypeKey])
        let data = try Data(contentsOf: url)
        let type = values.contentType
        return AttachmentUpload(
            name: values.name ?? url.lastPathComponent,
            mimeType: type?.preferredMIMEType,
            size: values.fileSize ?? data.count,
            data: data
        )
    }

    static func canLoadDroppedFile(from provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }

    static func loadDroppedFiles(from providers: [NSItemProvider]) async throws -> [AttachmentUpload] {
        var attachments: [AttachmentUpload] = []
        for provider in providers where canLoadDroppedFile(from: provider) {
            if let attachment = try await loadDroppedFile(from: provider) {
                attachments.append(attachment)
            }
        }
        return attachments
    }

    private static func loadDroppedFile(from provider: NSItemProvider) async throws -> AttachmentUpload? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AttachmentUpload?, Error>) in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                do {
                    guard let url = fileURL(from: item) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: try load(from: url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func fileURL(from item: Any?) -> URL? {
        let url: URL?
        if let itemURL = item as? URL {
            url = itemURL
        } else if let itemURL = item as? NSURL {
            url = itemURL as URL
        } else if let data = item as? Data {
            url = fileURL(from: data)
        } else if let value = item as? String {
            url = URL(string: value)
        } else {
            url = nil
        }

        guard let url, url.isFileURL else { return nil }
        return url
    }

    private static func fileURL(from data: Data) -> URL? {
        if let value = String(data: data, encoding: .utf8),
           let url = URL(string: value) {
            return url
        }
        return URL(dataRepresentation: data, relativeTo: nil)
    }
}
