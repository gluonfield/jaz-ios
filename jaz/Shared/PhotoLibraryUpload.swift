import CoreTransferable
import Foundation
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
        let data = try isVideo ? Self.stagedMovie(at: url, expectedSize: size) : Self.readPhoto(at: url, expectedSize: size)

        let output: Data
        let type: UTType
        if isVideo {
            guard let movieType = attributes.contentType, movieType.conforms(to: .movie) else {
                throw Failure.unreadable
            }
            type = movieType
            output = data
        } else {
            guard let image = UploadPicture.prepareImportedImage(data) else { throw Failure.unreadable }
            (output, type) = image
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

    private static func readPhoto(at url: URL, expectedSize: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: expectedSize + 1) ?? Data()
        guard data.count <= CloudRunFilePath.maxUploadSizeBytes else { throw Failure.tooLarge }
        guard data.count == expectedSize else { throw Failure.unreadable }
        return data
    }

    private static func stagedMovie(at url: URL, expectedSize: Int) throws -> Data {
        let manager = FileManager.default
        let staged = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: url, to: staged)
        let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size else { throw Failure.unreadable }
        guard size <= CloudRunFilePath.maxUploadSizeBytes else { throw Failure.tooLarge }
        guard size == expectedSize else { throw Failure.unreadable }
        // Data retains the mapping after unlinking our copy. The picker can
        // release its original file without invalidating the draft's bytes.
        return try Data(contentsOf: staged, options: .alwaysMapped)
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
