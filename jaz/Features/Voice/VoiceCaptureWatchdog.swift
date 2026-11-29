import Foundation

/// Only time spent on a connected media transport counts against the microphone.
nonisolated struct VoiceCaptureWatchdog {
    enum Event: Equatable {
        case waiting, started, failed(String)
    }

    private static let timeout: Duration = .seconds(6)
    private var connectedSince: ContinuousClock.Instant?
    private var lastProgress: ContinuousClock.Instant?
    private var lastDuration: Double = 0
    private var started = false

    mutating func observe(
        connected: Bool, muted: Bool, duration: Double, packets: UInt64, now: ContinuousClock.Instant
    ) -> Event {
        guard connected else {
            connectedSince = nil
            lastProgress = nil
            return .waiting
        }
        let connectionStart = connectedSince ?? now
        connectedSince = connectionStart
        if muted || duration > lastDuration {
            lastProgress = now
        }
        lastDuration = duration

        if started {
            if now - (lastProgress ?? connectionStart) >= Self.timeout {
                return .failed("The microphone stopped capturing audio.")
            }
        } else {
            // Duration and outbound packets also count during silence.
            if duration > 0, packets > 0 {
                started = true
                return .started
            }
            if now - connectionStart >= Self.timeout {
                return .failed(duration == 0
                    ? "No microphone audio was captured."
                    : "Microphone audio could not reach the voice connection.")
            }
        }
        return .waiting
    }
}
