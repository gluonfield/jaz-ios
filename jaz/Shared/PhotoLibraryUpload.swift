import CoreTransferable
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picker hands out its file only for the duration of the import closure.
nonisolated struct PhotoLibraryUpload: Transferable {
    let upload: AttachmentUpload

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try Self(url: received.file, isVideo: true)
        }
        FileRepresentation(importedContentType: .image) { received in
            try Self(url: received.file, isVideo: false)
        }
    }

    init(url: URL, isVideo: Bool) throws {
        // The existing Cloud upload client accepts at most 100 MiB per file.
        // Bound memory before reading a camera-roll video into an upload.
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        guard let size = attributes.fileSize, size > 0 else { throw Failure.unreadable }
        guard size <= CloudRunFilePath.maxUploadSizeBytes else { throw Failure.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: size + 1) ?? Data()
        guard data.count <= CloudRunFilePath.maxUploadSizeBytes else { throw Failure.tooLarge }
        guard data.count == size else { throw Failure.unreadable }

        let output: Data
        let type: UTType
        if isVideo {
            guard let movieType = attributes.contentType, movieType.conforms(to: .movie) else {
                throw Failure.unreadable
            }
            type = movieType
            output = data
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0,
                  let sourceType = CGImageSourceGetType(source),
                  let actualType = UTType(sourceType as String) else { throw Failure.unreadable }
            let isInline = actualType.preferredMIMEType.map(UploadPicture.inlineMIMETypes.contains) == true
            let compact = UploadPicture.compact(data, onlyIfSmaller: isInline)
            type = compact?.type ?? actualType
            output = compact?.data ?? data
        }
        guard output.count <= CloudRunFilePath.maxUploadSizeBytes else { throw Failure.tooLarge }
        guard let ext = type.preferredFilenameExtension, let mimeType = type.preferredMIMEType else {
            throw Failure.unreadable
        }
        let stem = isVideo ? "video" : "photo"
        upload = AttachmentUpload(
            name: "\(stem)-\(UUID().uuidString.prefix(8)).\(ext)", mimeType: mimeType,
            size: output.count, data: output
        )
    }

    enum Failure: LocalizedError {
        case unreadable, tooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: "This item couldn’t be read from the photo library."
            case .tooLarge: "This item exceeds the 100 MiB upload limit."
            }
        }
    }
}
