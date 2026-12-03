import Foundation
import Network
@preconcurrency import WebRTC

/// Native iOS WebRTC peer and audio-session transport backed by `stasel/WebRTC`.
@MainActor
final class NativeWebRTCTransport: LiveVoicePeerTransport {
    private enum AudioPreparation {
        case idle
        case starting(Task<VoiceAudioDevice.PreparedAudio, Error>)
        case ready
    }

    private static let initializedSSL: Void = {
        RTCInitializeSSL()
    }()

    /// Signaling sends SDP once, so give the active interface time to provide
    /// its candidates. ICE-lite can still discover candidates during checks.
    private static let iceGatheringWindow: Duration = .seconds(2)
    private static let candidateSettleWindow: Duration = .milliseconds(25)
    private static let levelPollInterval: Duration = .milliseconds(80)
    private static var releasingAudio: Task<Void, Never>?

    var onDataChannelMessage: ((String) -> Void)?
    var onDataChannelClose: (() -> Void)?
    var onConnectionFailed: ((String) -> Void)?
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)?
    var onMicrophoneStarted: (() -> Void)?
    var onAudioInterruption: ((Bool) -> Void)?
    var startupTrace: LiveVoiceTrace?

    var isDataChannelOpen: Bool {
        dataChannel?.readyState == .open
    }

    private let audioDevice: VoiceAudioDevice
    private var audioPreparation: AudioPreparation = .idle
    private var factory: RTCPeerConnectionFactory?
    private var peer: RTCPeerConnection?
    private var delegateProxy: PeerDelegateProxy?
    private var localAudioTrack: RTCAudioTrack?
    private var remoteAudioTracks: [RTCAudioTrack] = []
    private var dataChannel: RTCDataChannel?
    private var levelTimer: Task<Void, Never>?
    private var iceContinuation: CheckedContinuation<String, Error>?
    private var iceDeadlineTask: Task<Void, Never>?
    private var iceSettleTask: Task<Void, Never>?
    private var iceAllowEarlyOffer = false
    private var microphoneMuted = false
    private var speakerMuted = false
    private var closed = false

    init(audioDevice: VoiceAudioDevice = VoiceAudioDevice()) {
        self.audioDevice = audioDevice
        audioDevice.setCallbacks(
            onAudioEvent: { [weak self] stage, detail in
                Task { @MainActor [weak self] in
                    guard let self, !self.closed else { return }
                    self.startupTrace?(stage, LiveVoiceTraceDetail(detail: detail))
                }
            },
            onInterruptionChanged: { [weak self] interrupted in
                Task { @MainActor [weak self] in
                    guard let self, !self.closed else { return }
                    self.onAudioInterruption?(interrupted)
                }
            },
            onAudioFailure: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, !self.closed else { return }
                    self.onConnectionFailed?(message)
                }
            }
        )
    }

    func prepareAudio() async throws {
        await Self.releasingAudio?.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let preparation: Task<VoiceAudioDevice.PreparedAudio, Error>
        switch audioPreparation {
        case .ready:
            return
        case let .starting(task):
            preparation = task
        case .idle:
            startupTrace?("audio_preparation_started", LiveVoiceTraceDetail())
            preparation = Task.detached(priority: .userInitiated) { [audioDevice] in
                try Task.checkCancellation()
                return try audioDevice.prepare()
            }
            audioPreparation = .starting(preparation)
            _ = Self.initializedSSL
        }
        let prepared = try await preparation.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if case .starting = audioPreparation {
            audioPreparation = .ready
            startupTrace?("audio_prepared", LiveVoiceTraceDetail(detail: prepared.unitName))
            startupTrace?("audio_aec_mode", LiveVoiceTraceDetail(detail: prepared.aecMode.rawValue))
            if prepared.retriedVoiceProcessing {
                startupTrace?("audio_vpio_retried", LiveVoiceTraceDetail(detail: prepared.unitName))
            }
        }
    }

    isolated deinit {
        close()
    }

    func createOffer(withDataChannel: Bool) async throws -> String {
        try Task.checkCancellation()
        guard peer == nil else { throw LiveVoiceError("This voice connection already has an offer.") }
        guard !closed else { throw CancellationError() }

        _ = Self.initializedSSL
        // Late-bound VoiceAudioDevice allows offer/ICE generation to overlap
        // AVAudioSession + VoiceProcessingIO startup without waiting.
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil, audioDevice: audioDevice)
        self.factory = factory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceServers = []
        let peerConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let proxy = PeerDelegateProxy(owner: self)
        guard let peer = factory.peerConnection(with: configuration, constraints: peerConstraints, delegate: proxy) else {
            throw LiveVoiceError("Could not prepare the microphone connection.")
        }
        self.delegateProxy = proxy
        self.peer = peer

        // Avoid double-AEC fighting when hardware VoiceProcessingIO is active;
        // enable software WebRTC EC/NS/AGC only if RemoteIO fallback is in use.
        let softwareAEC = audioDevice.needsSoftwareAEC ? "true" : "false"
        let audioConstraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: [
                "googEchoCancellation": softwareAEC,
                "googNoiseSuppression": softwareAEC,
                "googAutoGainControl": softwareAEC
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
        startupTrace?("ice_gathering_started", LiveVoiceTraceDetail())
        try await applyLocalDescription(offer, on: peer)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let iceResult = try await waitForICEGathering(on: peer, allowEarlyOffer: withDataChannel)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }

        guard let sdp = peer.localDescription?.sdp, !sdp.isEmpty else {
            throw LiveVoiceError("Could not prepare the microphone connection.")
        }
        startupTrace?("ice_gathering_finished", LiveVoiceTraceDetail(detail: iceResult))
        return sdp
    }

    func setRemoteAnswer(_ sdp: String) async throws {
        try Task.checkCancellation()
        guard !closed, let peer else { throw CancellationError() }
        if case .starting = audioPreparation {
            try await prepareAudio()
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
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

    func setMicrophoneGated(_ gated: Bool) {
        audioDevice.setMicrophoneGated(gated)
    }

    func setSpeakerMuted(_ muted: Bool) {
        speakerMuted = muted
        for track in remoteAudioTracks {
            track.isEnabled = !muted
        }
    }

    func playReadyChime() {
        guard !closed, !speakerMuted else { return }
        audioDevice.playReadyChime()
    }

    func noteBargeInStarted() {
        audioDevice.noteBargeInStarted()
    }

    func clearBargeInDuck() {
        audioDevice.clearBargeInDuck()
    }

    func consumeBargeInOverlapMS() -> Double? {
        audioDevice.consumeBargeInOverlapMS()
    }

    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !closed else { return nil }
        closed = true
        finishICEGathering(throwing: CancellationError())
        levelTimer?.cancel()
        levelTimer = nil
        let preparation = audioPreparation
        audioPreparation = .idle
        onDataChannelMessage = nil
        onDataChannelClose = nil
        onConnectionFailed = nil
        onLevels = nil
        onMicrophoneStarted = nil
        onAudioInterruption = nil
        startupTrace = nil
        audioDevice.setCallbacks()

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
        }
        let attached = factory != nil
        if attached {
            audioDevice.close()
        }
        peer = nil
        factory = nil
        delegateProxy = nil
        switch preparation {
        case .idle:
            return nil
        case let .starting(task):
            task.cancel()
            return releaseAudio(after: task)
        case .ready:
            return attached ? nil : releaseAudio()
        }
    }

    private func releaseAudio(after preparation: Task<VoiceAudioDevice.PreparedAudio, Error>? = nil) -> Task<Void, Never> {
        let cleanup = Task.detached(priority: .userInitiated) { [audioDevice] in
            // Join startup off the main actor before touching AVAudioSession.
            _ = await preparation?.result
            audioDevice.close()
        }
        Self.releasingAudio = cleanup
        return cleanup
    }

    // MARK: - Delegate callbacks (MainActor)

    fileprivate func handleConnectionState(_ state: RTCPeerConnectionState) {
        guard !closed else { return }
        if state == .failed {
            let message = peer?.iceConnectionState == .failed
                ? "Voice could not establish a media connection (WebRTC ICE failed)."
                : "Voice media transport failed (WebRTC peer connection failed)."
            onConnectionFailed?(message)
        }
    }

    fileprivate func handleICEUpdate() {
        guard !closed, iceContinuation != nil, let peer else { return }
        if peer.iceGatheringState == .complete {
            finishICEGathering(returning: "complete")
            return
        }
        guard iceAllowEarlyOffer, iceSettleTask == nil,
              let sdp = peer.localDescription?.sdp,
              Self.hasViableBundledAudioCandidate(sdp)
        else { return }
        iceSettleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.candidateSettleWindow)
            } catch {
                return
            }
            self?.finishICEGathering(returning: "candidate_ready")
        }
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

    // MARK: - Event-driven ICE gathering

    private func waitForICEGathering(on peer: RTCPeerConnection, allowEarlyOffer: Bool) async throws -> String {
        if peer.iceGatheringState == .complete {
            return "complete"
        }
        iceAllowEarlyOffer = allowEarlyOffer
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                iceContinuation = continuation
                iceDeadlineTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: Self.iceGatheringWindow)
                    } catch {
                        return
                    }
                    self?.finishICEGathering(returning: "timeout")
                }
                // Re-evaluate synchronously in case a candidate or completion arrived
                // before the continuation was installed.
                handleICEUpdate()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishICEGathering(throwing: CancellationError())
            }
        }
    }

    private func finishICEGathering(returning result: String) {
        iceDeadlineTask?.cancel()
        iceDeadlineTask = nil
        iceSettleTask?.cancel()
        iceSettleTask = nil
        iceAllowEarlyOffer = false
        guard let continuation = iceContinuation else { return }
        iceContinuation = nil
        continuation.resume(returning: result)
    }

    private func finishICEGathering(throwing error: Error) {
        iceDeadlineTask?.cancel()
        iceDeadlineTask = nil
        iceSettleTask?.cancel()
        iceSettleTask = nil
        iceAllowEarlyOffer = false
        guard let continuation = iceContinuation else { return }
        iceContinuation = nil
        continuation.resume(throwing: error)
    }

    /// The Local OpenAI connection sends the offer once and has no STUN/TURN
    /// servers to wait for. Keep the full window if the SDP has no usable UDP path.
    static func hasViableBundledAudioCandidate(_ sdp: String) -> Bool {
        let lines = sdp.split(whereSeparator: \.isNewline)
        let bundlePrefix = "a=group:BUNDLE "
        guard let group = lines.first(where: { $0.hasPrefix(bundlePrefix) }),
              let tag = group.dropFirst(bundlePrefix.count).split(whereSeparator: \.isWhitespace).first,
              let mediaStart = lines.firstIndex(where: { $0.hasPrefix("m=audio ") })
        else { return false }
        let audio = lines.dropFirst(mediaStart + 1).prefix { !$0.hasPrefix("m=") }
        guard audio.contains("a=mid:\(tag)") else { return false }
        for line in audio where line.hasPrefix("a=candidate:") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 8, fields[1] == "1", fields[2].lowercased() == "udp",
                  let port = UInt16(fields[5]), port > 0, fields[6] == "typ",
                  fields[7] == "host" || fields[7] == "srflx"
            else { continue }
            let address = String(fields[4])
            if let ipv4 = IPv4Address(address) {
                let bytes = ipv4.rawValue
                if bytes[0] > 0, bytes[0] < 224, bytes[0] != 127, bytes.prefix(2) != Data([169, 254]) { return true }
            } else if let ipv6 = IPv6Address(address) {
                let bytes = ipv6.rawValue
                if (bytes[0] & 0xe0) == 0x20 { return true }
            }
        }
        return false
    }

    private func startLevelPolling() {
        levelTimer?.cancel()
        levelTimer = Task { @MainActor [weak self] in
            var capture = VoiceCaptureWatchdog()
            var firstPacketSeen = false
            while !Task.isCancelled {
                guard let self, !Task.isCancelled, !closed, let peer else { return }
                let stats = await readAudioStats(from: peer)
                guard !Task.isCancelled, !closed else { return }
                if !firstPacketSeen, stats.sentPackets > 0 {
                    firstPacketSeen = true
                    startupTrace?("first_outbound_rtp", LiveVoiceTraceDetail())
                }
                switch capture.observe(
                    connected: peer.connectionState == .connected,
                    muted: microphoneMuted || audioDevice.isInterrupted,
                    duration: stats.captureDuration,
                    packets: stats.sentPackets,
                    now: .now
                ) {
                case .waiting:
                    break
                case .started:
                    onMicrophoneStarted?()
                case let .failed(message):
                    onConnectionFailed?(audioDevice.inputFailure ?? message)
                    return
                }
                let mic = (microphoneMuted || audioDevice.isInterrupted || audioDevice.isMicrophoneGated) ? 0 : stats.microphone
                let out = speakerMuted ? 0 : stats.playback
                onLevels?(max(mic, out), mic)
                try? await Task.sleep(for: Self.levelPollInterval)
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
private nonisolated final class PeerDelegateProxy: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    private weak var owner: NativeWebRTCTransport?

    init(owner: NativeWebRTCTransport) {
        self.owner = owner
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
            owner?.handleICEUpdate()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor [weak owner] in
            owner?.handleICEUpdate()
        }
    }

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
