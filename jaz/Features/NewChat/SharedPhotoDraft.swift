import Foundation
import Observation

/// The inbox is the durable draft. Loaded uploads are a cache of its published files.
@MainActor @Observable
final class SharedPhotoDraft {
    private struct Batch {
        let directory: URL
        var photos: [SharedPhotoUpload]? = nil
    }

    private var batches: [Batch] = []

    var hasPhotos: Bool { batches.contains { $0.photos?.isEmpty != true } }
    var nextBatch: URL? { batches.first { $0.photos == nil }?.directory }
    var uploads: [AttachmentUpload] { batches.flatMap { $0.photos?.map(\.upload) ?? [] } }

    func refresh(in root: URL) throws {
        let loaded = Dictionary(uniqueKeysWithValues: batches.compactMap { batch in
            batch.photos?.isEmpty == false ? (batch.directory, batch) : nil
        })
        batches = try SharedPhotoInbox.batches(in: root).map { loaded[$0] ?? Batch(directory: $0) }
    }

    func load(_ directory: URL) async -> String? {
        let result = await Task.detached(priority: .userInitiated) {
            Result { try AttachmentUploadLoader.sharedPhotos(in: directory) }
        }.value
        guard !Task.isCancelled, let index = batches.firstIndex(where: { $0.directory == directory }),
              batches[index].photos == nil else { return nil }
        do {
            let loaded = try result.get()
            if loaded.photos.isEmpty {
                try Self.removeFromInbox(directory)
                batches.remove(at: index)
            } else {
                batches[index].photos = loaded.photos
            }
            return loaded.skippedPhotos ? SharedPhotoInbox.Failure.unsupported.localizedDescription : nil
        } catch {
            // Leave files in place after a read failure and retry on the next refresh.
            batches[index].photos = []
            return error.localizedDescription
        }
    }

    func remove(_ ids: Set<AttachmentUpload.ID>) -> String? {
        var failure: String?
        for index in batches.indices.reversed() {
            guard let photos = batches[index].photos else { continue }
            let removed = photos.filter { ids.contains($0.upload.id) }
            guard !removed.isEmpty else { continue }
            do {
                if removed.count == photos.count {
                    try Self.removeFromInbox(batches[index].directory)
                    batches.remove(at: index)
                } else {
                    for photo in removed {
                        try Self.removeFromInbox(photo.source)
                        batches[index].photos?.removeAll { $0.upload.id == photo.upload.id }
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
        }
        return failure
    }

    private static func removeFromInbox(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Removal is idempotent if the file or batch is already gone.
        }
    }
}
