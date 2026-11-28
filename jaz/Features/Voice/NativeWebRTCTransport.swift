import AVFoundation
import Foundation
@preconcurrency import WebRTC

/// Native iOS WebRTC peer and audio-session transport backed by `stasel/WebRTC`.
/// Replaces `WKWebView` so live voice can start in the background from a
/// `LiveActivityIntent` and connect without blocking on full multi-interface ICE.
@MainActor
final class NativeWebRTCTransport: LiveVoicePeerTransport {
    private static let sharedFactory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        RTCAudioSession.sharedInstance().useManualAudio = true
        return RTCPeerConnectionFactory()
    }()

    /// Bounded fast ICE wait: OpenAI and Claude answer with public ICE-lite
    /// candidates, so waiting for every Wi-Fi/Cellular/VPN/mDNS interface to
    /// finish gathering adds seconds of dead time for no gain.
    private static let fastICEWindow: Duration = .milliseconds(120)
    private static let levelPollInterval: Duration = .milliseconds(80)

    var onDataChannelMessage: ((String) -> Void)?
    var onDataChannelClose: (() -> Void)?
    var onConnectionFailed: (() -> Void)?
    var onLevels: ((_ level: Double, _ microphone: Double) -> Void)?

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
    private var interruptionObserver: NSObjectProtocol?
    private var audioSessionActivated = false
    private var microphoneMuted = false
    private var speakerMuted = false
    private var closed = false

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func prepareAudioSession() throws {
        guard !audioSessionActivated else { return }
        _ = Self.sharedFactory
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.useManualAudio = true
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try audio.setActive(true)
        } catch {
            throw LiveVoiceError("The microphone could not open: \(SystemErrorText.describing(error))")
        }
        audioSessionActivated = true
        rtcSession.isAudioEnabled = true
        installInterruptionObserver()
    }

    func createOffer(withDataChannel: Bool) async throws -> String {
        guard !closed else { throw CancellationError() }
        try prepareAudioSession()

        let factory = Self.sharedFactory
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
        peer.add(track, streamIds: ["stream0"])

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
        guard !closed, let peer else { throw CancellationError() }
        let description = RTCSessionDescription(type: .answer, sdp: sdp)
        try await applyRemoteDescription(description, on: peer)
        guard !closed else { return }
        RTCAudioSession.sharedInstance().isAudioEnabled = true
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
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        onDataChannelMessage = nil
        onDataChannelClose = nil
        onConnectionFailed = nil
        onLevels = nil

        localAudioTrack?.isEnabled = false
        localAudioTrack = nil
        for track in remoteAudioTracks {
            track.isEnabled = false
        }
        remoteAudioTracks.removeAll()
        dataChannel?.delegate = nil
        dataChannel?.close()
        dataChannel = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
        delegateProxy = nil

        if audioSessionActivated {
            audioSessionActivated = false
            RTCAudioSession.sharedInstance().isAudioEnabled = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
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
            onConnectionFailed?()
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

    private func installInterruptionObserver() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard !closed, audioSessionActivated, let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
        else { return }
        switch type {
        case .began:
            RTCAudioSession.sharedInstance().isAudioEnabled = false
        case .ended:
            let options = optionsRaw.map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if options.contains(.shouldResume) {
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            RTCAudioSession.sharedInstance().isAudioEnabled = true
        @unknown default:
            break
        }
    }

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
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.levelPollInterval)
                guard let self, !Task.isCancelled, !closed, let peer else { return }
                let levels = await readAudioLevels(from: peer)
                guard !Task.isCancelled, !closed else { return }
                let mic = microphoneMuted ? 0 : levels.microphone
                let out = speakerMuted ? 0 : levels.playback
                onLevels?(max(mic, out), mic)
            }
        }
    }

    private func readAudioLevels(from peer: RTCPeerConnection) async -> (microphone: Double, playback: Double) {
        await withCheckedContinuation { continuation in
            peer.statistics { report in
                var mic: Double = 0
                var playback: Double = 0
                for stat in report.statistics.values {
                    guard stat.values["kind"] as? String == "audio" else { continue }
                    if stat.type == "media-source", let raw = (stat.values["audioLevel"] as? NSNumber)?.doubleValue {
                        mic = max(mic, min(1, raw * 3.5))
                    } else if stat.type == "inbound-rtp", let raw = (stat.values["audioLevel"] as? NSNumber)?.doubleValue {
                        playback = max(playback, min(1, raw * 3.5))
                    }
                }
                continuation.resume(returning: (mic, playback))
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
