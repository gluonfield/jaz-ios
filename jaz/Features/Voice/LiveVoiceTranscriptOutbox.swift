import CryptoKit
import Foundation

/// A call can be dismissed while its final transcript is still saving. Keep those
/// updates ordered and journaled until the backend acknowledges them.
@MainActor
final class LiveVoiceTranscriptOutbox {
    private static var active: [String: WeakOutbox] = [:]
    private var client: APIClient
    private let sessionID: String
    private let journalURL: URL
    private var pending: [LiveVoiceMessage] = []
    private var saving: Task<Void, Error>?
    private var retry: Task<Void, Never>?
    private var retryDelay: Double = 1

    static func shared(client: APIClient, sessionID: String) -> LiveVoiceTranscriptOutbox {
        active = active.filter { $0.value.value != nil }
        let key = "\(client.baseURL)\n\(sessionID)"
        if let existing = active[key]?.value {
            existing.client = client
            return existing
        }
        let outbox = LiveVoiceTranscriptOutbox(client: client, sessionID: sessionID)
        active[key] = WeakOutbox(value: outbox)
        return outbox
    }

    private struct WeakOutbox {
        weak var value: LiveVoiceTranscriptOutbox?
    }

    init(client: APIClient, sessionID: String, directory: URL? = nil) {
        self.client = client
        self.sessionID = sessionID
        let identity = Data("\(client.baseURL)\n\(sessionID)".utf8)
        let key = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        let directory = directory ?? URL.applicationSupportDirectory.appending(path: "VoiceTranscripts", directoryHint: .isDirectory)
        journalURL = directory.appending(path: "\(key).json")
        if let data = try? Data(contentsOf: journalURL),
           let restored = try? JSONDecoder().decode([LiveVoiceMessage].self, from: data) {
            pending = restored
        }
    }

    func save(_ messages: [LiveVoiceMessage]) async throws {
        try enqueue(messages)
        try await flush()
    }

    func enqueue(_ messages: [LiveVoiceMessage]) throws {
        for message in messages {
            if let index = pending.firstIndex(where: { $0.callID == message.callID && $0.id == message.id }) {
                pending[index] = message
            } else {
                pending.append(message)
            }
        }
        try journal()
    }

    func flush() async throws {
        retry?.cancel()
        retry = nil
        if let saving {
            try await saving.value
            return
        }
        guard !pending.isEmpty else { return }
        let task = Task { @MainActor in
            defer { saving = nil }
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
                _ = try await client.postData("/v1/sessions/\(sessionID)/voice/transcript", body: batch)
                pending.removeAll { batch.contains($0) }
                try journal()
            }
        }
        saving = task
        do {
            try await task.value
            retryDelay = 1
        } catch {
            if case APIError.http(let status, _) = error,
               (400..<500).contains(status),
               status != 408,
               status != 429 {
                throw error
            }
            let delay = retryDelay
            retryDelay = min(retryDelay * 2, 30)
            retry = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(delay))
                    try await flush()
                } catch {
                    // flush retains the journal and schedules its next retry.
                }
            }
            throw error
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
