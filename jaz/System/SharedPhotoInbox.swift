import Foundation

/// The Share extension stages photos here without signing in or contacting a server.
/// The app only sees complete batches: a directory rename publishes each share.
nonisolated enum SharedPhotoInbox {
    static let appGroup = "group.jazresearch.jaz"
    static let maximumPhotos = 5
    static let maximumBatchBytes = 40 * 1_024 * 1_024
    static let maximumPhotoBytes = 20 * 1_024 * 1_024

    enum Failure: LocalizedError {
        case unavailable, unsupported, tooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable: "Jaz could not access its shared photo inbox."
            case .unsupported: "Jaz could not read one of the selected images."
            case .tooLarge: "Share smaller images or fewer at a time (20 MB per image, 40 MB per share)."
            }
        }
    }

    static func root() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            throw Failure.unavailable
        }
        return container.appending(path: "SharedPhotos", directoryHint: .isDirectory)
    }

    static func begin(in root: URL) throws -> URL {
        let staging = root.appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ])
        return staging
    }

    static func publish(_ staging: URL, in root: URL) throws {
        let batch = root.appending(path: String(staging.lastPathComponent.dropFirst()), directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: staging, to: batch)
    }

    static func batches(in root: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey], options: .skipsHiddenFiles
        )
        .filter {
            UUID(uuidString: $0.lastPathComponent) != nil
                && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        .sorted {
            let left = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return left == right ? $0.lastPathComponent < $1.lastPathComponent : left < right
        }
    }

    static func files(in batch: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: batch, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func photoSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw Failure.unsupported }
        guard size <= maximumPhotoBytes else { throw Failure.tooLarge }
        return size
    }
}
