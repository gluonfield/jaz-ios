import Foundation

/// Only time spent on a connected media transport counts against the microphone.
nonisolated struct VoiceCaptureWatchdog {
    enum Event: Equatable {
        case waiting, started, failed(String)
    }

    private static let timeout: Duration = .seconds(6)
    private var deadline: ContinuousClock.Instant?
    private var lastDuration: Double = 0
    private var started = false

    mutating func observe(
        connected: Bool, muted: Bool, duration: Double, packets: UInt64, now: ContinuousClock.Instant
    ) -> Event {
        guard connected else {
            deadline = nil
            return .waiting
        }
        let expires = deadline ?? now + Self.timeout
        deadline = expires
        defer { lastDuration = duration }

        if started {
            if muted || duration > lastDuration {
                deadline = now + Self.timeout
            } else if now >= expires {
                return .failed("The microphone stopped capturing audio.")
            }
            return .waiting
        }

        // Duration and outbound packets also count during silence.
        if duration > 0, packets > 0 {
            started = true
            deadline = now + Self.timeout
            return .started
        }
        guard now >= expires else { return .waiting }
        return .failed(duration == 0
            ? "No microphone audio was captured."
            : "Microphone audio could not reach the voice connection.")
    }
}
