import Foundation
@testable import jaz

/// Deterministic in-memory peer transport for testing `LiveVoiceSession`,
/// `LiveVoiceSignaling`, and `LiveVoiceStore` without requiring live hardware.
@MainActor
final class StubVoicePeerTransport: LiveVoicePeerTransport {
    var onDataChannelMessage: ((String) -> Void)?
    var onDataChannelClose: (() -> Void)?
    var onConnectionFailed: ((String) -> Void)?
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)?
    var onMicrophoneStarted: (() -> Void)?
    var onAudioInterruption: ((Bool) -> Void)?
    var startupTrace: LiveVoiceTrace?

    var isDataChannelOpen = false
    var offerError: Error?
    var answerError: Error?
    var offerSDP = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
    var autoStartOnAnswer = true
    var autoCaptureOnAnswer = true
    var acknowledgeClose = true
    var simulatedBargeInOverlapMS: Double?

    private(set) var createOfferCalls: [Bool] = []
    private(set) var receivedAnswers: [String] = []
    private(set) var sentMessages: [String] = []
    private(set) var microphoneMuted = false
    private(set) var microphoneGated = true
    private(set) var speakerMuted = false
    private(set) var readyChimeCount = 0
    private(set) var bargeInCount = 0
    private(set) var bargeInClearCount = 0
    private(set) var closed = false

    var audioPreparation: (() async throws -> Void)?

    func prepareAudio() async throws {
        try await audioPreparation?()
    }

    func createOffer(withDataChannel: Bool) async throws -> String {
        createOfferCalls.append(withDataChannel)
        if let offerError {
            throw offerError
        }
        return offerSDP
    }

    func setRemoteAnswer(_ sdp: String) async throws {
        receivedAnswers.append(sdp)
        if let answerError {
            throw answerError
        }
        isDataChannelOpen = true
        if autoCaptureOnAnswer {
            startupTrace?("first_outbound_rtp", LiveVoiceTraceDetail())
            onMicrophoneStarted?()
        }
        if autoStartOnAnswer {
            Task { @MainActor [weak self] in
                guard let self, !closed else { return }
                emitDataChannelMessage(#"{"type":"session.started"}"#)
            }
        }
    }

    func sendDataChannelMessage(_ text: String) throws {
        guard isDataChannelOpen else {
            throw LiveVoiceError("Voice data channel is not open.")
        }
        sentMessages.append(text)
        if acknowledgeClose, let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["type"] as? String == "session.close" {
            Task { @MainActor [weak self] in
                guard let self, !closed else { return }
                emitDataChannelMessage(#"{"type":"session.closed"}"#)
            }
        }
    }

    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
    }

    func setMicrophoneGated(_ gated: Bool) {
        microphoneGated = gated
    }

    func setSpeakerMuted(_ muted: Bool) {
        speakerMuted = muted
    }

    func playReadyChime() {
        readyChimeCount += 1
    }

    func noteBargeInStarted() {
        bargeInCount += 1
    }

    func clearBargeInDuck() {
        bargeInClearCount += 1
    }

    func consumeBargeInOverlapMS() -> Double? {
        defer { simulatedBargeInOverlapMS = nil }
        return simulatedBargeInOverlapMS
    }

    @discardableResult
    func close() -> Task<Void, Never>? {
        closed = true
        isDataChannelOpen = false
        return nil
    }

    func emitDataChannelMessage(_ text: String) {
        onDataChannelMessage?(text)
    }

    func emitEvent(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else { return }
        emitDataChannelMessage(text)
    }

    func emitLevels(level: Double, microphone: Double) {
        onLevels?(level, microphone)
    }
}
