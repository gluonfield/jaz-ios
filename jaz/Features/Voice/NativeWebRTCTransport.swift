import AVFoundation
import Foundation
@preconcurrency import WebRTC

/// Native iOS WebRTC peer and audio-session transport backed by `stasel/WebRTC`.
@MainActor
final class NativeWebRTCTransport: LiveVoicePeerTransport {
    private static let audioOptions: AVAudioSession.CategoryOptions = [
        .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker
    ]
    private static let sharedFactory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let configuration = RTCAudioSessionConfiguration.webRTC()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        configuration.mode = AVAudioSession.Mode.voiceChat.rawValue
        configuration.categoryOptions = audioOptions
        RTCAudioSessionConfiguration.setWebRTC(configuration)
        return RTCPeerConnectionFactory()
    }()

    /// Bounded fast ICE wait: OpenAI and Claude answer with public ICE-lite
    /// candidates, so waiting for every Wi-Fi/Cellular/VPN/mDNS interface to
    /// finish gathering adds seconds of dead time for no gain.
    private static let fastICEWindow: Duration = .milliseconds(120)
    private static let levelPollInterval: Duration = .milliseconds(80)
    private static let captureTimeout: Duration = .seconds(6)

    var onDataChannelMessage: ((String) -> Void)?
    var onDataChannelClose: (() -> Void)?
    var onConnectionFailed: ((String) -> Void)?
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)?
    var onMicrophoneStarted: (() -> Void)?

    var isDataChannelOpen: Bool {
        dataChannel?.readyState == .open
    }

    private var peer: RTCPeerConnection?
    private var delegateProxy: PeerDelegateProxy?
    private var localAudioTrack: RTCAudioTrack?
    private var remoteAudioTracks: [RTCAudioTrack] = []
    private var dataChannel: RTCDataChannel?
    private var iceWaiter: CheckedContinuation<Void, Never>?
    private var iceTimer: Task<Void, Never>?
    private var levelTimer: Task<Void, Never>?
    private var microphoneMuted = false
    private var speakerMuted = false
    private var closed = false

    isolated deinit {
        close()
    }

    private func activateAudioSession() throws {
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        do {
            try rtcSession.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: Self.audioOptions
            )
            try rtcSession.setActive(true)
        } catch {
            throw LiveVoiceError("The microphone could not open: \(SystemErrorText.describing(error))")
        }
    }

    func createOffer(withDataChannel: Bool) async throws -> String {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard peer == nil else { throw LiveVoiceError("This voice connection already has an offer.") }

        let factory = Self.sharedFactory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceServers = []
        let peerConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let proxy = PeerDelegateProxy(owner: self)
        guard let peer = factory.peerConnection(with: configuration, constraints: peerConstraints, delegate: proxy) else {
            throw LiveVoiceError("Could not prepare the microphone connection.")
        }
        do {
            try activateAudioSession()
        } catch {
            peer.close()
            throw error
        }
        self.delegateProxy = proxy
        // A stored peer owns one balanced audio activation. WebRTC starts and
        // recovers its own audio unit as tracks become ready.
        self.peer = peer
        RTCAudioSession.sharedInstance().add(proxy)

        let audioConstraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: [
                "googEchoCancellation": "true",
                "googNoiseSuppression": "true",
                "googAutoGainControl": "true"
            ]
        )
        let source = factory.audioSource(with: audioConstraints)
        let track = factory.audioTrack(with: source, trackId: "audio0")
        track.isEnabled = !microphoneMuted
        self.localAudioTrack = track
        guard peer.add(track, streamIds: ["stream0"]) != nil else {
            throw LiveVoiceError("Could not attach the microphone to the voice connection.")
        }

        if withDataChannel {
            let dcConfig = RTCDataChannelConfiguration()
            dcConfig.isOrdered = true
            let channel = peer.dataChannel(forLabel: "oai-events", configuration: dcConfig)
            channel?.delegate = proxy
            self.dataChannel = channel
        }

        let offerConstraints = RTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveAudio": "true"],
            optionalConstraints: nil
        )
        let offer = try await makeOffer(on: peer, constraints: offerConstraints)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        try await applyLocalDescription(offer, on: peer)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        await waitForFastICE(on: peer)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }

        guard let sdp = peer.localDescription?.sdp, !sdp.isEmpty else {
            throw LiveVoiceError("Could not prepare the microphone connection.")
        }
        return sdp
    }

    func setRemoteAnswer(_ sdp: String) async throws {
        try Task.checkCancellation()
        guard !closed, let peer else { throw CancellationError() }
        let description = RTCSessionDescription(type: .answer, sdp: sdp)
        try await applyRemoteDescription(description, on: peer)
        guard !closed else { return }
        startLevelPolling()
    }

    func sendDataChannelMessage(_ text: String) throws {
        guard !closed, let channel = dataChannel, channel.readyState == .open else {
            throw LiveVoiceError("Voice data channel is not open.")
        }
        let buffer = RTCDataBuffer(data: Data(text.utf8), isBinary: false)
        guard channel.sendData(buffer) else {
            throw LiveVoiceError("Voice could not send message over data channel.")
        }
    }

    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
        localAudioTrack?.isEnabled = !muted
    }

    func setSpeakerMuted(_ muted: Bool) {
        speakerMuted = muted
        for track in remoteAudioTracks {
            track.isEnabled = !muted
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        iceTimer?.cancel()
        iceTimer = nil
        resumeICEWaiter()
        levelTimer?.cancel()
        levelTimer = nil
        onDataChannelMessage = nil
        onDataChannelClose = nil
        onConnectionFailed = nil
        onLevels = nil
        onMicrophoneStarted = nil

        localAudioTrack?.isEnabled = false
        localAudioTrack = nil
        for track in remoteAudioTracks {
            track.isEnabled = false
        }
        remoteAudioTracks.removeAll()
        dataChannel?.delegate = nil
        dataChannel?.close()
        dataChannel = nil
        if let peer {
            peer.delegate = nil
            peer.close()
            self.peer = nil
            let rtcSession = RTCAudioSession.sharedInstance()
            if let delegateProxy {
                rtcSession.remove(delegateProxy)
            }
            rtcSession.lockForConfiguration()
            defer { rtcSession.unlockForConfiguration() }
            try? rtcSession.setActive(false)
        }
        delegateProxy = nil
    }

    // MARK: - Delegate callbacks (MainActor)

    fileprivate func handleICEGatheringState(_ state: RTCIceGatheringState) {
        guard !closed else { return }
        if state == .complete {
            resumeICEWaiter()
        }
    }

    fileprivate func handleConnectionState(_ state: RTCPeerConnectionState) {
        guard !closed else { return }
        if state == .failed {
            onConnectionFailed?("Voice disconnected. Start voice again to reconnect.")
        }
    }

    fileprivate func handleAudioStartFailure(_ error: String) {
        guard !closed else { return }
        onConnectionFailed?("The microphone could not start: \(error)")
    }

    fileprivate func handleRemoteAudioTrack(_ track: RTCAudioTrack) {
        guard !closed else { return }
        track.isEnabled = !speakerMuted
        if !remoteAudioTracks.contains(where: { $0 === track }) {
            remoteAudioTracks.append(track)
        }
    }

    fileprivate func handleDataChannelState(_ state: RTCDataChannelState) {
        guard !closed else { return }
        if state == .closed {
            onDataChannelClose?()
        }
    }

    fileprivate func handleDataChannelMessage(_ data: Data) {
        guard !closed, let text = String(data: data, encoding: .utf8) else { return }
        onDataChannelMessage?(text)
    }

    // MARK: - Helpers

    private func waitForFastICE(on peer: RTCPeerConnection) async {
        if peer.iceGatheringState == .complete || closed {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if peer.iceGatheringState == .complete || closed {
                    continuation.resume()
                    return
                }
                iceWaiter = continuation
                iceTimer?.cancel()
                iceTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: Self.fastICEWindow)
                    self?.resumeICEWaiter()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeICEWaiter()
            }
        }
    }

    private func resumeICEWaiter() {
        iceTimer?.cancel()
        iceTimer = nil
        iceWaiter?.resume()
        iceWaiter = nil
    }

    private func startLevelPolling() {
        levelTimer?.cancel()
        levelTimer = Task { @MainActor [weak self] in
            let startupDeadline = ContinuousClock.now + Self.captureTimeout
            var lastCapture = ContinuousClock.now
            var lastDuration: Double = 0
            var captureStarted = false
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.levelPollInterval)
                guard let self, !Task.isCancelled, !closed, let peer else { return }
                let stats = await readAudioStats(from: peer)
                guard !Task.isCancelled, !closed else { return }
                let now = ContinuousClock.now
                if microphoneMuted || stats.captureDuration > lastDuration {
                    lastCapture = now
                }
                lastDuration = stats.captureDuration
                if !captureStarted {
                    // Signal level can be zero even when the microphone is capturing silence.
                    if stats.captureDuration > 0, stats.sentPackets > 0 {
                        captureStarted = true
                        onMicrophoneStarted?()
                    } else if now >= startupDeadline {
                        let message = stats.captureDuration == 0
                            ? "No microphone audio was captured."
                            : "Microphone audio could not reach the voice connection."
                        onConnectionFailed?(message)
                        return
                    }
                } else if now - lastCapture >= Self.captureTimeout {
                    onConnectionFailed?("The microphone stopped capturing audio.")
                    return
                }
                let mic = microphoneMuted ? 0 : stats.microphone
                let out = speakerMuted ? 0 : stats.playback
                onLevels?(max(mic, out), mic)
            }
        }
    }

    private struct AudioStats: Sendable {
        var microphone: Double = 0
        var playback: Double = 0
        var captureDuration: Double = 0
        var sentPackets: UInt64 = 0
    }

    private func readAudioStats(from peer: RTCPeerConnection) async -> AudioStats {
        await withCheckedContinuation { continuation in
            peer.statistics { report in
                var audio = AudioStats()
                for stat in report.statistics.values {
                    guard stat.values["kind"] as? String == "audio" else { continue }
                    let level = (stat.values["audioLevel"] as? NSNumber)?.doubleValue ?? 0
                    switch stat.type {
                    case "media-source":
                        audio.microphone = max(audio.microphone, min(1, level * 3.5))
                        audio.captureDuration = max(audio.captureDuration, (stat.values["totalSamplesDuration"] as? NSNumber)?.doubleValue ?? 0)
                    case "inbound-rtp":
                        audio.playback = max(audio.playback, min(1, level * 3.5))
                    case "outbound-rtp":
                        audio.sentPackets = max(audio.sentPackets, (stat.values["packetsSent"] as? NSNumber)?.uint64Value ?? 0)
                    default:
                        break
                    }
                }
                continuation.resume(returning: audio)
            }
        }
    }

    private func makeOffer(on peer: RTCPeerConnection, constraints: RTCMediaConstraints) async throws -> RTCSessionDescription {
        try await withCheckedThrowingContinuation { continuation in
            peer.offer(for: constraints) { sdp, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let sdp {
                    continuation.resume(returning: sdp)
                } else {
                    continuation.resume(throwing: LiveVoiceError("Could not create voice offer."))
                }
            }
        }
    }

    private func applyLocalDescription(_ description: RTCSessionDescription, on peer: RTCPeerConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(description) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func applyRemoteDescription(_ description: RTCSessionDescription, on peer: RTCPeerConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(description) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

/// Nonisolated WebRTC delegate bridge: WebRTC delivers callbacks on its internal
/// signaling thread, so this proxy never assumes MainActor isolation directly.
private nonisolated final class PeerDelegateProxy: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, RTCAudioSessionDelegate, @unchecked Sendable {
    private weak var owner: NativeWebRTCTransport?

    init(owner: NativeWebRTCTransport) {
        self.owner = owner
    }

    func audioSession(_ audioSession: RTCAudioSession, audioUnitStartFailedWithError error: any Error) {
        let message = SystemErrorText.describing(error)
        Task { @MainActor [weak owner] in
            owner?.handleAudioStartFailure(message)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        let tracks = stream.audioTracks
        Task { @MainActor [weak owner] in
            for track in tracks {
                owner?.handleRemoteAudioTrack(track)
            }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        Task { @MainActor [weak owner] in
            owner?.handleICEGatheringState(newState)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak owner] in
            owner?.handleConnectionState(newState)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        guard let track = transceiver.receiver.track as? RTCAudioTrack else { return }
        Task { @MainActor [weak owner] in
            owner?.handleRemoteAudioTrack(track)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        guard let track = rtpReceiver.track as? RTCAudioTrack else { return }
        Task { @MainActor [weak owner] in
            owner?.handleRemoteAudioTrack(track)
        }
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        Task { @MainActor [weak owner] in
            owner?.handleDataChannelState(state)
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        Task { @MainActor [weak owner] in
            owner?.handleDataChannelMessage(data)
        }
    }
}
