import Foundation

/// Owns voice call diagnostic buffering, batch upload, and barge-in overlap timing.
@MainActor
final class LiveVoiceDiagnostics {
    private let client: APIClient
    private let sessionID: String
    private let endpoints: LiveVoiceEndpoints
    private var startedAt: ContinuousClock.Instant = .now
    private var callID: String?
    private var queue: [LiveVoiceDiagnostic] = []
    private var flushTask: Task<Void, Never>?

    init(client: APIClient, sessionID: String, endpoints: LiveVoiceEndpoints = .local) {
        self.client = client
        self.sessionID = sessionID
        self.endpoints = endpoints
    }

    func beginCall(callID: String, startedAt: ContinuousClock.Instant) {
        self.callID = callID
        self.startedAt = startedAt
    }

    func record(
        _ stage: String,
        _ detail: LiveVoiceTraceDetail = LiveVoiceTraceDetail(),
        at instant: ContinuousClock.Instant = .now,
        autoFlush: Bool
    ) {
        guard let callID else { return }
        let elapsed = startedAt.duration(to: instant)
        let elapsedMS = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
        queue.append(LiveVoiceDiagnostic(
            id: UUID().uuidString.lowercased(),
            callID: callID,
            stage: stage,
            requestID: detail.requestID,
            userTurnID: detail.userTurnID,
            eventID: detail.eventID,
            sourceSeq: detail.sourceSeq,
            at: ISODate.formatFractional(),
            elapsedMS: max(0, elapsedMS),
            providerStartMS: detail.providerStartMS,
            providerEndMS: detail.providerEndMS,
            detail: detail.detail
        ))
        if autoFlush, flushTask == nil {
            flushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.flushNow()
            }
        }
    }

    func recordBargeInOverlap(
        started: ContinuousClock.Instant,
        hardwareOverlapMS: Double?,
        userTurnID: String?,
        autoFlush: Bool
    ) {
        let elapsed = started.duration(to: .now)
        let turnOverlapMS = Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1e15
        let overlapMS = max(0, hardwareOverlapMS ?? turnOverlapMS)
        record(
            "barge_in_overlap",
            LiveVoiceTraceDetail(userTurnID: userTurnID, detail: "\(Int(overlapMS.rounded())) ms"),
            autoFlush: autoFlush
        )
    }

    func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        guard !queue.isEmpty else { return }
        var batches: [[LiveVoiceDiagnostic]] = []
        while !queue.isEmpty {
            let batch = Array(queue.prefix(32))
            queue.removeFirst(batch.count)
            batches.append(batch)
        }
        let client = self.client
        let path = endpoints.diagnosticsPath(sessionID: sessionID)
        Task {
            for batch in batches {
                _ = try? await client.postData(path, body: batch)
            }
        }
    }
}
