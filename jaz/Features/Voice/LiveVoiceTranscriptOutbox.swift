import CryptoKit
import Foundation
import Observation

/// Owns transcript journaling, batching and retry even after the call is dismissed.
@MainActor
@Observable
final class LiveVoiceTranscriptOutbox {
    private(set) var error = ""

    private static var active: [String: WeakOutbox] = [:]
    @ObservationIgnored private var client: APIClient
    @ObservationIgnored private let sessionID: String
    @ObservationIgnored private var endpoints: LiveVoiceEndpoints
    @ObservationIgnored private let journalURL: URL
    @ObservationIgnored private var pending: [LiveVoiceMessage] = []
    @ObservationIgnored private var saving: Task<Void, Error>?
    @ObservationIgnored private var scheduledFlush: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: Double = 1
    @ObservationIgnored private var automaticRetryBlocked = false

    static func shared(
        client: APIClient,
        sessionID: String,
        endpoints: LiveVoiceEndpoints = .local
    ) -> LiveVoiceTranscriptOutbox {
        active = active.filter { $0.value.value != nil }
        let key = "\(client.baseURL)\n\(endpoints.mode.rawValue)\n\(sessionID)"
        if let existing = active[key]?.value {
            existing.client = client
            existing.endpoints = endpoints
            return existing
        }
        let outbox = LiveVoiceTranscriptOutbox(client: client, sessionID: sessionID, endpoints: endpoints)
        active[key] = WeakOutbox(value: outbox)
        return outbox
    }

    private struct WeakOutbox {
        weak var value: LiveVoiceTranscriptOutbox?
    }

    init(
        client: APIClient,
        sessionID: String,
        endpoints: LiveVoiceEndpoints = .local,
        directory: URL? = nil
    ) {
        self.client = client
        self.sessionID = sessionID
        self.endpoints = endpoints
        let identity = Data("\(client.baseURL)\n\(sessionID)".utf8)
        let key = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        let directory = directory ?? URL.applicationSupportDirectory.appending(path: "VoiceTranscripts", directoryHint: .isDirectory)
        journalURL = directory.appending(path: "\(key).json")
        if let data = try? Data(contentsOf: journalURL),
           let restored = try? JSONDecoder().decode([LiveVoiceMessage].self, from: data) {
            pending = restored
        }
    }

    func enqueue(_ messages: [LiveVoiceMessage], final: Bool = false) throws {
        for message in messages {
            if let index = pending.firstIndex(where: { $0.callID == message.callID && $0.id == message.id }) {
                pending[index] = message
            } else {
                pending.append(message)
            }
        }
        defer { scheduleFlush(after: final ? .zero : .milliseconds(250)) }
        do {
            try journal()
        } catch {
            self.error = "Could not preserve voice transcript: \(error.localizedDescription)"
            throw error
        }
    }

    /// Close/failure flushes respect permanent HTTP rejection. Reopening voice
    /// explicitly calls `flush` to retry with the current device credentials.
    func flushPending() {
        scheduleFlush(after: .zero)
    }

    func flush() async throws {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        automaticRetryBlocked = false
        if let saving {
            try await saving.value
            return
        }
        guard !pending.isEmpty else { return }
        let task = Task { @MainActor in
            do {
                while !pending.isEmpty {
                    var batch: [LiveVoiceMessage] = []
                    var bytes = 2
                    for message in pending.prefix(32) {
                        let size = try JSONEncoder().encode(message).count + 1
                        if !batch.isEmpty && bytes + size > 256 * 1024 {
                            break
                        }
                        batch.append(message)
                        bytes += size
                    }
                    _ = try await client.postData(endpoints.transcriptPath(sessionID: sessionID), body: batch)
                    pending.removeAll { batch.contains($0) }
                    try journal()
                }
                saving = nil
                retryDelay = 1
                error = ""
            } catch {
                // Publish completion and retry policy in this task before another
                // enqueue can observe an idle writer with an unclassified failure.
                saving = nil
                if case APIError.http(let status, _) = error {
                    automaticRetryBlocked = (400..<500).contains(status) && status != 408 && status != 429
                }
                let recovery = automaticRetryBlocked ? "Reconnect voice to retry." : "Retrying…"
                self.error = "Couldn't save voice conversation: \(error.localizedDescription). \(recovery)"
                let delay = retryDelay
                retryDelay = min(retryDelay * 2, 30)
                scheduleFlush(after: .seconds(delay))
                throw error
            }
        }
        saving = task
        try await task.value
    }

    private func scheduleFlush(after delay: Duration) {
        guard !automaticRetryBlocked, saving == nil, !pending.isEmpty else { return }
        scheduledFlush?.cancel()
        scheduledFlush = Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
                scheduledFlush = nil
                try await flush()
            } catch {
                // Flush exposes failure and owns the next retry; the journal remains.
            }
        }
    }

    private func journal() throws {
        if pending.isEmpty {
            if FileManager.default.fileExists(atPath: journalURL.path) {
                try FileManager.default.removeItem(at: journalURL)
            }
            return
        }
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(pending)
        try data.write(to: journalURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
