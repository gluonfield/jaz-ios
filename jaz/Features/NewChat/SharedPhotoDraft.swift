import Foundation
import Observation

/// The inbox is the durable draft. Loaded uploads are a cache of its published files.
@MainActor @Observable
final class SharedPhotoDraft {
    private struct Batch {
        enum State {
            case pending
            case loaded([SharedPhotoUpload])
            case unreadable
        }

        let directory: URL
        var state: State = .pending

        var isPending: Bool {
            if case .pending = state { return true }
            return false
        }

        var photos: [SharedPhotoUpload] {
            if case let .loaded(photos) = state { return photos }
            return []
        }
    }

    private var batches: [Batch] = []
    private var submitting: Set<AttachmentUpload.ID> = []

    var hasPhotos: Bool { nextBatch != nil || !uploads.isEmpty }
    var nextBatch: URL? { batches.first(where: \.isPending)?.directory }
    var uploads: [AttachmentUpload] {
        batches.flatMap(\.photos).map(\.upload).filter { !submitting.contains($0.id) }
    }

    func refresh(in root: URL) throws {
        let loaded = Dictionary(uniqueKeysWithValues: batches.compactMap { batch in
            batch.photos.isEmpty ? nil : (batch.directory, batch)
        })
        batches = try SharedPhotoInbox.batches(in: root).map { loaded[$0] ?? Batch(directory: $0) }
    }

    func load(_ directory: URL) async -> String? {
        let result = await Task.detached(priority: .userInitiated) {
            Result { try AttachmentUploadLoader.sharedPhotos(in: directory) }
        }.value
        guard !Task.isCancelled, let index = batches.firstIndex(where: { $0.directory == directory }),
              batches[index].isPending else { return nil }
        do {
            let loaded = try result.get()
            if loaded.photos.isEmpty {
                try Self.removeFromInbox(directory)
                batches.remove(at: index)
            } else {
                batches[index].state = .loaded(loaded.photos)
            }
            return loaded.skippedPhotos ? SharedPhotoInbox.Failure.unsupported.localizedDescription : nil
        } catch {
            // Leave files in place after a read failure and retry on the next refresh.
            batches[index].state = .unreadable
            return error.localizedDescription
        }
    }

    /// A reopened composer can use other photos while the server decides this send.
    func reserve(_ ids: Set<AttachmentUpload.ID>) -> Set<AttachmentUpload.ID> {
        let reserved = ids.intersection(uploads.map(\.id))
        submitting.formUnion(reserved)
        return reserved
    }

    func release(_ ids: Set<AttachmentUpload.ID>) {
        submitting.subtract(ids)
    }

    func remove(_ ids: Set<AttachmentUpload.ID>) -> String? {
        guard !ids.isEmpty else { return nil }
        var failure: String?
        for index in batches.indices.reversed() {
            var photos = batches[index].photos
            let removed = photos.filter { ids.contains($0.upload.id) }
            guard !removed.isEmpty else { continue }
            do {
                if removed.count == photos.count {
                    try Self.removeFromInbox(batches[index].directory)
                    batches.remove(at: index)
                } else {
                    for photo in removed {
                        try Self.removeFromInbox(photo.source)
                        photos.removeAll { $0.upload.id == photo.upload.id }
                        batches[index].state = .loaded(photos)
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
