import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum AttachmentUploadLoader {
    static let droppedFileTypeIdentifiers = [UTType.fileURL.identifier]

    /// Loads one photo-library selection. Photos have no filename, so one
    /// is made from the content type.
    static func load(from item: PhotosPickerItem) async throws -> AttachmentUpload? {
        guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
        return await picture(data, type: item.supportedContentTypes.first, stem: "image")
    }

    /// A picture from the library or the camera as it is uploaded: at the
    /// size a model reads, where that is smaller than it was taken.
    static func picture(_ data: Data, type: UTType?, stem: String) async -> AttachmentUpload {
        let compact = await Task.detached(priority: .userInitiated) {
            UploadPicture.compact(data)
        }.value
        let type = compact?.type ?? type
        let data = compact?.data ?? data
        return AttachmentUpload(
            name: "\(stem)-\(UUID().uuidString.prefix(8)).\(type?.preferredFilenameExtension ?? "jpg")",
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

/// A camera photo is several megabytes and a model reads it at about two
/// thousand pixels a side, so a picture leaves the phone at that size. It
/// is a fraction of the bytes, which is what a weak link gets through.
nonisolated enum UploadPicture {
    static let maxPixelSize = 2_048
    static let quality = 0.8

    /// The picture scaled to fit `maxPixelSize` and encoded again: JPEG, or
    /// PNG when it has transparency. Nil when that is no smaller, or the
    /// data is not one still picture.
    static func compact(_ data: Data) -> (data: Data, type: UTType)? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) == 1
        else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        // Asked of the file: turning a photo upright redraws it with an
        // alpha channel it never had.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let type: UTType = properties?[kCGImagePropertyHasAlpha] as? Bool == true ? .png : .jpeg
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination), encoded.length < data.count else { return nil }
        return (encoded as Data, type)
    }
}
