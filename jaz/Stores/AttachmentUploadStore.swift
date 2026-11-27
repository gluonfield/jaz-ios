import Foundation
import Observation
import UIKit

/// Where a file is on its way to its thread.
enum AttachmentTransferState: Equatable {
    /// The share of its bytes the network has taken so far.
    case uploading(Double)
    case uploaded(Attachment)
    case failed(String)
}

/// One file's upload, observed on its own so its progress redraws its tile
/// alone.
@MainActor
@Observable
final class AttachmentTransfer {
    let upload: AttachmentUpload
    let sessionID: String
    fileprivate(set) var state = AttachmentTransferState.uploading(0)
    @ObservationIgnored fileprivate var task: Task<Attachment, Error>?
    /// The try whose progress counts; an earlier try's late reports are dropped.
    @ObservationIgnored fileprivate var attempt = 0

    fileprivate init(upload: AttachmentUpload, sessionID: String) {
        self.upload = upload
        self.sessionID = sessionID
    }

    fileprivate func report(_ fraction: Double, from attempt: Int) {
        guard attempt == self.attempt, case let .uploading(sent) = state, fraction > sent else { return }
        state = .uploading(fraction)
    }
}

/// The files each composer holds and their uploads. A file starts uploading
/// the moment it is attached, so a send reuses what has arrived and waits
/// only for what is still on its way.
@MainActor
@Observable
final class AttachmentUploadStore {
    /// How many files upload at once. Each holds a second copy of its bytes
    /// while it is sent, and a weak link shared between more moves none.
    private static let concurrentUploads = 3

    private let connection: ConnectionStore
    /// The waits before a dropped upload is tried again.
    private let retryDelays: [Duration]
    private var drafts: [String: [AttachmentUpload]] = [:]
    private var transfers: [AttachmentUpload.ID: AttachmentTransfer] = [:]
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var queued: [CheckedContinuation<Void, Never>] = []

    init(connection: ConnectionStore, retryDelays: [Duration] = [.seconds(1), .seconds(4)]) {
        self.connection = connection
        self.retryDelays = retryDelays
    }

    /// The files waiting in the composer that keeps its draft under `key`.
    func draft(_ key: String) -> [AttachmentUpload] {
        drafts[key] ?? []
    }

    /// Adds a file to a composer's draft and starts sending it to the thread.
    func attach(_ upload: AttachmentUpload, to key: String, sessionID: String) {
        drafts[key, default: []].append(upload)
        start(transfer(of: upload, to: sessionID))
    }

    /// Takes a file out of a draft and stops its upload.
    func remove(_ id: AttachmentUpload.ID, from key: String) {
        drafts[key]?.removeAll { $0.id == id }
        discard(id)
    }

    /// Hands a draft's files to a send. Their uploads carry on, and
    /// `uploaded` collects them.
    func take(_ key: String) -> [AttachmentUpload] {
        drafts.removeValue(forKey: key) ?? []
    }

    func transfer(for id: AttachmentUpload.ID) -> AttachmentTransfer? {
        transfers[id]
    }

    /// Whether a draft holds a file that did not arrive; it is retried or
    /// removed before the draft can be sent.
    func hasFailure(in key: String) -> Bool {
        draft(key).contains { upload in
            if case .failed = transfers[upload.id]?.state { return true }
            return false
        }
    }

    func retry(_ id: AttachmentUpload.ID) {
        guard let transfer = transfers[id], case .failed = transfer.state else { return }
        start(transfer)
    }

    /// The files as the thread's server holds them, in order. Those that
    /// have arrived are returned at once and the rest are waited for; a file
    /// no composer attached, or one that failed, is sent now.
    func uploaded(
        _ uploads: [AttachmentUpload],
        sessionID: String,
        didUpload: (Int, Attachment) -> Void = { _, _ in }
    ) async throws -> [Attachment] {
        // The send owns the files from here: whatever it leaves is let go.
        defer {
            for upload in uploads {
                discard(upload.id)
            }
        }
        let tasks = uploads.map { upload -> Task<Attachment, Error> in
            let transfer = transfer(of: upload, to: sessionID)
            if case .failed = transfer.state {
                return start(transfer)
            }
            return transfer.task ?? start(transfer)
        }
        var attachments: [Attachment] = []
        for (index, task) in tasks.enumerated() {
            let attachment = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            TranscriptImageStore.shared.seedUpload(uploads[index], as: attachment.id, sessionID: sessionID)
            attachments.append(attachment)
            didUpload(index, attachment)
        }
        return attachments
    }

    func reset() {
        for id in Array(transfers.keys) {
            discard(id)
        }
        drafts = [:]
    }

    /// The file's transfer to this thread, made if it has none there.
    private func transfer(of upload: AttachmentUpload, to sessionID: String) -> AttachmentTransfer {
        if let transfer = transfers[upload.id], transfer.sessionID == sessionID {
            return transfer
        }
        discard(upload.id)
        let transfer = AttachmentTransfer(upload: upload, sessionID: sessionID)
        transfers[upload.id] = transfer
        return transfer
    }

    private func discard(_ id: AttachmentUpload.ID) {
        transfers.removeValue(forKey: id)?.task?.cancel()
    }

    @discardableResult
    private func start(_ transfer: AttachmentTransfer) -> Task<Attachment, Error> {
        transfer.task?.cancel()
        transfer.state = .uploading(0)
        let task = Task { [weak self] in
            do {
                guard let self else { throw CancellationError() }
                let attachment = try await self.send(transfer)
                try Task.checkCancellation()
                transfer.state = .uploaded(attachment)
                return attachment
            } catch {
                // A stopped upload has been removed or begun again.
                if !Task.isCancelled {
                    transfer.state = .failed(error.localizedDescription)
                }
                throw error
            }
        }
        transfer.task = task
        return task
    }

    /// Sends the file, trying again when the link dropped it.
    private func send(_ transfer: AttachmentTransfer) async throws -> Attachment {
        guard let repository = connection.repository else { throw APIError.missingRepository }
        await takeSlot()
        defer { returnSlot() }
        // An upload under way when the app leaves the screen is given the
        // time iOS allows to finish.
        let background = BackgroundTime(name: "Upload attachment")
        defer { background.end() }
        var failures = 0
        while true {
            try Task.checkCancellation()
            transfer.attempt += 1
            let attempt = transfer.attempt
            transfer.state = .uploading(0)
            do {
                return try await repository.uploadAttachment(
                    sessionID: transfer.sessionID,
                    attachment: transfer.upload
                ) { fraction in
                    Task { @MainActor in
                        transfer.report(fraction, from: attempt)
                    }
                }
            } catch where failures < retryDelays.count && Self.isDropped(error) {
                try await Task.sleep(for: retryDelays[failures])
                failures += 1
            }
        }
    }

    /// Whether the link or a busy server lost the upload, as opposed to the
    /// server refusing the file.
    private static func isDropped(_ error: Error) -> Bool {
        switch error {
        case let error as URLError:
            [
                .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .dataNotAllowed,
            ].contains(error.code)
        case let APIError.http(status, _):
            [408, 425, 429, 500, 502, 503, 504].contains(status)
        default:
            false
        }
    }

    private func takeSlot() async {
        if running < Self.concurrentUploads {
            running += 1
        } else {
            // The slot is handed over by the upload that returns it.
            await withCheckedContinuation { queued.append($0) }
        }
    }

    private func returnSlot() {
        if queued.isEmpty {
            running -= 1
        } else {
            queued.removeFirst().resume()
        }
    }
}

/// Time to finish work after the app leaves the screen. iOS ends the app if
/// the time runs out with it still held, so it lets go then too.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
