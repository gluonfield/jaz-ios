import Foundation
import Network
@preconcurrency import WebRTC

/// Native iOS WebRTC peer and audio-session transport backed by `stasel/WebRTC`.
@MainActor
final class NativeWebRTCTransport: LiveVoicePeerTransport {
    private enum AudioPreparation {
        case idle
        case starting(Task<String, Error>)
        case ready
    }

    private static let initializedSSL: Void = {
        RTCInitializeSSL()
    }()

    /// Signaling sends SDP once, so give the active interface time to provide
    /// its candidates. ICE-lite can still discover candidates during checks.
    private static let iceGatheringWindow: Duration = .seconds(2)
    private static let candidateSettleWindow: Duration = .milliseconds(200)
    private static let levelPollInterval: Duration = .milliseconds(80)
    private static var releasingAudio: Task<Void, Never>?

    var onDataChannelMessage: ((String) -> Void)?
    var onDataChannelClose: (() -> Void)?
    var onConnectionFailed: ((String) -> Void)?
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)?
    var onMicrophoneStarted: (() -> Void)?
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
    private var microphoneMuted = false
    private var speakerMuted = false
    private var closed = false

    init(audioDevice: VoiceAudioDevice = VoiceAudioDevice()) {
        self.audioDevice = audioDevice
    }

    func prepareAudio() async throws {
        await Self.releasingAudio?.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let preparation: Task<String, Error>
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
        let unit = try await preparation.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if case .starting = audioPreparation {
            audioPreparation = .ready
            startupTrace?("audio_prepared", LiveVoiceTraceDetail(detail: unit))
        }
    }

    isolated deinit {
        close()
    }

    func createOffer(withDataChannel: Bool) async throws -> String {
        try Task.checkCancellation()
        guard peer == nil else { throw LiveVoiceError("This voice connection already has an offer.") }

        guard !closed else { throw CancellationError() }
        guard case .ready = audioPreparation else {
            throw LiveVoiceError("Voice audio must be prepared before creating the WebRTC offer.")
        }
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

    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !closed else { return nil }
        closed = true
        levelTimer?.cancel()
        levelTimer = nil
        let preparation = audioPreparation
        audioPreparation = .idle
        onDataChannelMessage = nil
        onDataChannelClose = nil
        onConnectionFailed = nil
        onLevels = nil
        onMicrophoneStarted = nil
        startupTrace = nil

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
        if attached { return nil }
        switch preparation {
        case .idle:
            return nil
        case let .starting(task):
            task.cancel()
            return releaseUnattachedAudio(after: task)
        case .ready:
            return releaseUnattachedAudio()
        }
    }

    private func releaseUnattachedAudio(after preparation: Task<String, Error>? = nil) -> Task<Void, Never> {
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

    private func waitForICEGathering(on peer: RTCPeerConnection, allowEarlyOffer: Bool) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.iceGatheringWindow
        var viableSince: ContinuousClock.Instant?
        while !closed, peer.iceGatheringState != .complete {
            let now = clock.now
            guard now < deadline else { return "timeout" }
            if allowEarlyOffer, let sdp = peer.localDescription?.sdp, Self.hasViableBundledAudioCandidate(sdp) {
                let first = viableSince ?? now
                viableSince = first
                if first.duration(to: now) >= Self.candidateSettleWindow { return "candidate_ready" }
            } else {
                viableSince = nil
            }
            try await clock.sleep(until: min(deadline, now + .milliseconds(50)))
        }
        return "complete"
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
                    muted: microphoneMuted, duration: stats.captureDuration, packets: stats.sentPackets, now: .now
                ) {
                case .waiting:
                    break
                case .started:
                    onMicrophoneStarted?()
                case let .failed(message):
                    onConnectionFailed?(audioDevice.inputFailure ?? message)
                    return
                }
                let mic = microphoneMuted ? 0 : stats.microphone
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

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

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
