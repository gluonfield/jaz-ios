import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct SharedPhotoUpload: Sendable {
    let source: URL
    let upload: AttachmentUpload
}

enum AttachmentUploadLoader {
    static let droppedFileTypeIdentifiers = [UTType.fileURL.identifier]

    /// Reads a committed share batch away from the UI and uses the actual
    /// image type, not the host's suggested filename or UTI.
    nonisolated static func sharedPhotos(in batch: URL) throws -> (photos: [SharedPhotoUpload], skippedPhotos: Bool) {
        let files = try SharedPhotoInbox.files(in: batch)
        var remainingBytes = SharedPhotoInbox.maximumBatchBytes
        var photos: [SharedPhotoUpload] = []
        for url in files.prefix(SharedPhotoInbox.maximumPhotos) {
            let bytes: Int
            do {
                bytes = try SharedPhotoInbox.photoSize(url)
            } catch is SharedPhotoInbox.Failure {
                continue
            }
            guard bytes <= remainingBytes else { continue }
            remainingBytes -= bytes
            let data = try Data(contentsOf: url)
            guard data.count == bytes, let image = UploadPicture.prepareImportedImage(data),
                  image.type.preferredMIMEType.map(UploadPicture.inlineMIMETypes.contains) == true
            else { continue }
            photos.append(SharedPhotoUpload(source: url, upload: AttachmentUpload(
                name: "shared-photo-\(UUID().uuidString.prefix(8)).\(image.type.preferredFilenameExtension ?? "image")",
                mimeType: image.type.preferredMIMEType,
                size: image.data.count,
                data: image.data
            )))
        }
        return (photos, photos.isEmpty || photos.count != files.count)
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
    static let inlineMIMETypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// Detect the encoded image type. Convert formats such as HEIC to inline
    /// images even when the result is larger than the original.
    static func prepareImportedImage(_ data: Data) -> (data: Data, type: UTType)? {
        guard let source = imageSource(data),
              let sourceType = CGImageSourceGetType(source),
              let type = UTType(sourceType as String), type.conforms(to: .image)
        else { return nil }
        let inline = type.preferredMIMEType.map(inlineMIMETypes.contains) == true
        return compact(source, originalSize: data.count, onlyIfSmaller: inline) ?? (data, type)
    }

    /// Downscale and encode a JPEG or PNG, preserving supported animations and
    /// files that are already smaller unless the caller requests conversion.
    static func compact(_ data: Data, onlyIfSmaller: Bool = true) -> (data: Data, type: UTType)? {
        guard let source = imageSource(data) else { return nil }
        return compact(source, originalSize: data.count, onlyIfSmaller: onlyIfSmaller)
    }

    private static func imageSource(_ data: Data) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        return source
    }

    private static func compact(
        _ source: CGImageSource, originalSize: Int, onlyIfSmaller: Bool
    ) -> (data: Data, type: UTType)? {
        guard !onlyIfSmaller || CGImageSourceGetCount(source) == 1 else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
        // Asked of the file: turning a photo upright redraws it with an
        // alpha channel it never had.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let type: UTType = properties?[kCGImagePropertyHasAlpha] as? Bool == true ? .png : .jpeg
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination), !onlyIfSmaller || encoded.length < originalSize else { return nil }
        return (encoded as Data, type)
    }
}
