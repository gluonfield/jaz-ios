import AudioToolbox
import AVFAudio
import Foundation
import Synchronization
@preconcurrency import WebRTC

/// Pure route-change decision policy mirroring Grok Bot's `report | rebuild` model.
nonisolated enum VoiceAudioRoutePolicy {
    enum Action: Equatable, Sendable {
        case ignore
        case report
        case rebuild(reason: String)
        case restoreSpeakerAndReport
    }

    static func isIsolatedOutput(_ portType: AVAudioSession.Port) -> Bool {
        switch portType {
        case .headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE,
             .carAudio, .usbAudio, .builtInReceiver, .airPlay:
            return true
        default:
            return false
        }
    }

    static func isIsolatedRoute(portTypes: [AVAudioSession.Port]) -> Bool {
        !portTypes.isEmpty && portTypes.allSatisfy(isIsolatedOutput)
    }

    static func decide(
        reason: AVAudioSession.RouteChangeReason,
        currentSampleRate: Double,
        activeSampleRate: Double,
        inputStatus: OSStatus,
        processingIsVoice: Bool,
        outputPorts: [AVAudioSession.Port]
    ) -> Action {
        if inputStatus != noErr {
            return .rebuild(reason: "input_error")
        }
        if currentSampleRate > 0, activeSampleRate > 0, abs(currentSampleRate - activeSampleRate) > 1.0 {
            return .rebuild(reason: "sample_rate_changed")
        }
        switch reason {
        case .oldDeviceUnavailable:
            if processingIsVoice, outputPorts.contains(.builtInReceiver) {
                return .restoreSpeakerAndReport
            }
            return .report
        case .newDeviceAvailable, .categoryChange, .override, .wakeFromSleep, .routeConfigurationChange:
            return .report
        case .noSuitableRouteForCategory:
            return .rebuild(reason: "no_suitable_route")
        default:
            return .ignore
        }
    }
}

/// Full-duplex Core Audio device for WebRTC with late delegate binding,
/// 48 kHz / 10 ms buffer locking, clean `VoiceProcessingIO` retry,
/// atomic pre-ready silence gating, barge-in playout ducking/telemetry,
/// and route-change / interruption recovery.
nonisolated final class VoiceAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    typealias StartUnit = @Sendable (_ unit: AudioUnit, _ subtype: OSType) -> OSStatus

    enum AECMode: String, Equatable, Sendable {
        case hardwareVoiceProcessing = "hardware_vpio"
        case remoteIsolated = "remote_isolated"
        case remoteEarpieceFallback = "remote_earpiece_fallback"
    }

    struct PreparedAudio: Equatable, Sendable {
        let unitName: String
        let aecMode: AECMode
        let retriedVoiceProcessing: Bool
    }

    private struct Capture {
        let unit: VoiceAudioUnit
        let processing: VoiceAudioUnit.Processing
        let aecMode: AECMode
        let sampleRate: Double
        let bufferDuration: TimeInterval
        let inputLatency: TimeInterval
        let outputLatency: TimeInterval
    }

    private struct State {
        var capture: Capture?
        var delegate: (any RTCAudioDeviceDelegate)?
        var closed = false
        var resumePlaying = false
        var resumeRecording = false
        var observers: [NSObjectProtocol] = []
        var onAudioEvent: (@Sendable (_ stage: String, _ detail: String) -> Void)?
        var onInterruptionChanged: (@Sendable (Bool) -> Void)?
        var onAudioFailure: (@Sendable (String) -> Void)?
    }

    private static let preferredSampleRate: Double = 48_000
    private static let preferredIOBufferDuration: TimeInterval = 0.01

    private let startUnit: StartUnit
    private let retryDelay: TimeInterval
    private let io = VoiceAudioIOState()
    private let state = Mutex(State())
    private let recoveryQueue = DispatchQueue(label: "jaz.voice.audio.recovery", qos: .userInitiated)

    var inputFailure: String? {
        let status = io.inputStatus.load(ordering: .relaxed)
        return status == noErr ? nil : "AudioUnitRender(input) failed (\(SystemErrorText.audioStatus(status)))."
    }

    var isPlaying: Bool { io.playing.load(ordering: .relaxed) }
    var isRecording: Bool { io.recording.load(ordering: .relaxed) }
    var isInterrupted: Bool { io.interrupted.load(ordering: .acquiring) }
    var isMicrophoneGated: Bool { io.sendSilence.load(ordering: .acquiring) }
    var needsSoftwareAEC: Bool {
        state.withLock { $0.capture?.processing == .remote }
    }
    var aecMode: AECMode? {
        state.withLock { $0.capture?.aecMode }
    }

    var inputNumberOfChannels: Int { 1 }
    var outputNumberOfChannels: Int { 1 }
    var deviceInputSampleRate: Double {
        state.withLock { $0.capture?.sampleRate ?? Self.preferredSampleRate }
    }
    var deviceOutputSampleRate: Double { deviceInputSampleRate }
    var inputIOBufferDuration: TimeInterval {
        state.withLock { $0.capture?.bufferDuration ?? Self.preferredIOBufferDuration }
    }
    var outputIOBufferDuration: TimeInterval { inputIOBufferDuration }
    var inputLatency: TimeInterval { state.withLock { $0.capture?.inputLatency ?? 0 } }
    var outputLatency: TimeInterval { state.withLock { $0.capture?.outputLatency ?? 0 } }
    var isInitialized: Bool { state.withLock { $0.delegate != nil } }
    var isPlayoutInitialized: Bool { state.withLock { $0.capture != nil } }
    var isRecordingInitialized: Bool { state.withLock { $0.capture != nil } }

    init(
        retryDelay: TimeInterval = 0.08,
        startUnit: @escaping StartUnit = { unit, _ in AudioOutputUnitStart(unit) }
    ) {
        self.retryDelay = retryDelay
        self.startUnit = startUnit
    }

    deinit {
        removeObservers()
    }

    func setCallbacks(
        onAudioEvent: (@Sendable (_ stage: String, _ detail: String) -> Void)? = nil,
        onInterruptionChanged: (@Sendable (Bool) -> Void)? = nil,
        onAudioFailure: (@Sendable (String) -> Void)? = nil
    ) {
        state.withLock {
            $0.onAudioEvent = onAudioEvent
            $0.onInterruptionChanged = onInterruptionChanged
            $0.onAudioFailure = onAudioFailure
        }
    }

    /// Gates outbound microphone frames to digital silence while still running
    /// real hardware capture (so ICE/DTLS and `VoiceCaptureWatchdog` verify
    /// media flow without leaking room noise to server VAD before ready).
    func setMicrophoneGated(_ gated: Bool) {
        io.sendSilence.store(gated, ordering: .releasing)
    }

    /// Ducks local playout briefly on caller barge-in and starts tracking
    /// residual playback overlap telemetry.
    func noteBargeInStarted(duckDurationMS: Int64 = 150) {
        let now = Self.monotonicUptimeMS()
        io.bargeInStartMS.store(now, ordering: .releasing)
        io.bargeInLastAudioMS.store(0, ordering: .releasing)
        io.duckPlayoutUntilMS.store(now + duckDurationMS, ordering: .releasing)
    }

    func consumeBargeInOverlapMS() -> Double? {
        let start = io.bargeInStartMS.exchange(0, ordering: .acquiringAndReleasing)
        let last = io.bargeInLastAudioMS.exchange(0, ordering: .acquiringAndReleasing)
        guard start > 0, last >= start else { return nil }
        return Double(last - start)
    }

    func prepare() throws -> PreparedAudio {
        if state.withLock({ $0.closed }) {
            throw CancellationError()
        }
        let session = AVAudioSession.sharedInstance()
        do {
            let (prepared, retried) = try open(session)
            let delegateToNotify: (any RTCAudioDeviceDelegate)?
            let alreadyClosed: Bool = state.withLock { current in
                if current.closed {
                    return true
                }
                current.capture = prepared
                if let delegate = current.delegate {
                    prepared.unit.bind(to: delegate)
                }
                return false
            }
            if alreadyClosed {
                prepared.unit.stop()
                deactivate(session)
                throw CancellationError()
            }
            delegateToNotify = state.withLock { $0.delegate }
            installObservers()
            if let delegate = delegateToNotify {
                delegate.dispatchAsync {
                    delegate.notifyAudioInputParametersChange()
                    delegate.notifyAudioOutputParametersChange()
                }
            }
            return PreparedAudio(
                unitName: prepared.processing.rawValue,
                aecMode: prepared.aecMode,
                retriedVoiceProcessing: retried
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LiveVoiceError("The microphone could not start: \(error.localizedDescription)")
        }
    }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        // Supports late binding: `createOffer` may initialize the ADM before
        // `prepare()` finishes starting the hardware unit.
        state.withLock { current in
            current.delegate = delegate
            current.capture?.unit.bind(to: delegate)
        }
        return true
    }

    private func open(_ session: AVAudioSession) throws -> (Capture, Bool) {
        try configure(session, processing: .voice, defaultToSpeaker: true)
        do {
            try session.setActive(true)
        } catch {
            throw LiveVoiceError("VoiceProcessingIO AVAudioSession.setActive(true) failed: \(SystemErrorText.describing(error))")
        }
        do {
            return try startCapture(session)
        } catch {
            deactivate(session)
            throw error
        }
    }

    private func startCapture(_ session: AVAudioSession) throws -> (Capture, Bool) {
        do {
            let capture = try startUnit(.voice, aecMode: .hardwareVoiceProcessing, session: session)
            return (capture, false)
        } catch let firstFailure as VoiceAudioUnitFailure
            where firstFailure.step == .start && firstFailure.status == AVAudioSession.ErrorCode.unspecified.rawValue {
            // Attempt 2: most iOS background/foreground `'what'` errors are
            // transient AudioSession arbitration races. Reset cleanly and retry
            // hardware VoiceProcessingIO once before falling back.
            try? session.setActive(false)
            if retryDelay > 0 {
                Thread.sleep(forTimeInterval: retryDelay)
            }
            if state.withLock({ $0.closed }) {
                throw CancellationError()
            }
            do {
                try configure(session, processing: .voice, defaultToSpeaker: true)
                try session.setActive(true)
                let retried = try startUnit(.voice, aecMode: .hardwareVoiceProcessing, session: session)
                return (retried, true)
            } catch let secondFailure as VoiceAudioUnitFailure
                where secondFailure.step == .start && secondFailure.status == AVAudioSession.ErrorCode.unspecified.rawValue {
                // Attempt 3: hard fallback to RemoteIO preserves locked/background
                // Action Button reliability, while refusing blind uncancelled
                // speakerphone mode by routing unisolated output to earpiece.
                let outputs = session.currentRoute.outputs.map(\.portType)
                let isolated = VoiceAudioRoutePolicy.isIsolatedRoute(portTypes: outputs)
                let mode: AECMode = isolated ? .remoteIsolated : .remoteEarpieceFallback
                do {
                    try configure(session, processing: .remote, defaultToSpeaker: false)
                    if !isolated {
                        try? session.overrideOutputAudioPort(.none)
                    }
                    try session.setActive(true)
                    let fallback = try startUnit(.remote, aecMode: mode, session: session)
                    return (fallback, true)
                } catch {
                    throw LiveVoiceError("\(error.localizedDescription) Initial attempt: \(firstFailure.localizedDescription)")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LiveVoiceError("\(error.localizedDescription) Initial attempt: \(firstFailure.localizedDescription)")
            }
        }
    }

    private func configure(
        _ session: AVAudioSession,
        processing: VoiceAudioUnit.Processing,
        defaultToSpeaker: Bool
    ) throws {
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
        if defaultToSpeaker {
            options.insert(.defaultToSpeaker)
        }
        do {
            try session.setCategory(.playAndRecord, mode: processing.mode, options: options)
        } catch {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession.setCategory failed: \(SystemErrorText.describing(error))")
        }
        // Lock 48 kHz / 10 ms CoreAudio cadence to match WebRTC's native 10 ms ADM frame.
        try? session.setPreferredSampleRate(Self.preferredSampleRate)
        try? session.setPreferredIOBufferDuration(Self.preferredIOBufferDuration)
    }

    private func startUnit(
        _ processing: VoiceAudioUnit.Processing,
        aecMode: AECMode,
        session: AVAudioSession
    ) throws -> Capture {
        let sampleRate = session.sampleRate
        guard session.isInputAvailable, sampleRate > 0 else {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession input route is unavailable.")
        }
        let audioUnit = try VoiceAudioUnit(processing: processing, io: io)
        try audioUnit.start(sampleRate: sampleRate, using: startUnit)
        return Capture(
            unit: audioUnit,
            processing: processing,
            aecMode: aecMode,
            sampleRate: sampleRate,
            bufferDuration: session.ioBufferDuration,
            inputLatency: session.inputLatency,
            outputLatency: session.outputLatency
        )
    }

    func terminateDevice() -> Bool {
        stopIO()
        state.withLock { $0.delegate = nil }
        return true
    }

    func close() {
        let delegate = state.withLock { current -> (any RTCAudioDeviceDelegate)? in
            current.closed = true
            return current.delegate
        }
        removeObservers()
        if let delegate {
            delegate.dispatchSync { self.stopIO() }
        } else {
            stopIO()
        }
    }

    private func stopIO() {
        let existing: Capture? = state.withLock { current in
            current.closed = true
            let capture = current.capture
            current.capture = nil
            return capture
        }
        removeObservers()
        guard let existing else { return }
        io.playing.store(false, ordering: .relaxed)
        io.recording.store(false, ordering: .relaxed)
        io.interrupted.store(false, ordering: .relaxed)
        existing.unit.stop()
        deactivate(AVAudioSession.sharedInstance())
    }

    private func deactivate(_ session: AVAudioSession) {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func initializePlayout() -> Bool {
        state.withLock { $0.capture != nil || ($0.delegate != nil && !$0.closed) }
    }

    func initializeRecording() -> Bool {
        state.withLock { $0.capture != nil || ($0.delegate != nil && !$0.closed) }
    }

    func startPlayout() -> Bool {
        guard state.withLock({ $0.capture != nil || ($0.delegate != nil && !$0.closed) }) else { return false }
        if io.interrupted.load(ordering: .acquiring) {
            state.withLock { $0.resumePlaying = true }
            return true
        }
        io.playing.store(true, ordering: .releasing)
        return true
    }

    func startRecording() -> Bool {
        guard state.withLock({ $0.capture != nil || ($0.delegate != nil && !$0.closed) }) else { return false }
        if io.interrupted.load(ordering: .acquiring) {
            state.withLock { $0.resumeRecording = true }
            return true
        }
        io.recording.store(true, ordering: .releasing)
        return true
    }

    func stopPlayout() -> Bool {
        io.playing.store(false, ordering: .relaxed)
        state.withLock { $0.resumePlaying = false }
        return true
    }

    func stopRecording() -> Bool {
        io.recording.store(false, ordering: .relaxed)
        state.withLock { $0.resumeRecording = false }
        return true
    }

    // MARK: - Route change, interruption & media-reset recovery

    private func installObservers() {
        let center = NotificationCenter.default
        let alreadyInstalled = state.withLock { !$0.observers.isEmpty || $0.closed }
        guard !alreadyInstalled else { return }
        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) ?? .unknown
            self?.scheduleRouteChange(reason: reason)
        }
        let interruptionToken = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            guard let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            self?.scheduleInterruption(type: type, shouldResume: options.contains(.shouldResume))
        }
        let resetToken = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.scheduleMediaServicesReset()
        }
        let tokens = [routeToken, interruptionToken, resetToken]
        let discard = state.withLock { current -> Bool in
            if current.closed || !current.observers.isEmpty {
                return true
            }
            current.observers = tokens
            return false
        }
        if discard {
            for token in tokens {
                center.removeObserver(token)
            }
        }
    }

    private func removeObservers() {
        let tokens = state.withLock { current -> [NSObjectProtocol] in
            let existing = current.observers
            current.observers.removeAll()
            return existing
        }
        let center = NotificationCenter.default
        for token in tokens {
            center.removeObserver(token)
        }
    }

    func scheduleRouteChange(reason: AVAudioSession.RouteChangeReason) {
        recoveryQueue.async { [weak self] in
            self?.handleRouteChange(reason: reason)
        }
    }

    func scheduleInterruption(type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        recoveryQueue.async { [weak self] in
            self?.handleInterruption(type: type, shouldResume: shouldResume)
        }
    }

    func scheduleMediaServicesReset() {
        recoveryQueue.async { [weak self] in
            self?.handleMediaServicesReset()
        }
    }

    func handleRouteChange(
        reason: AVAudioSession.RouteChangeReason,
        overrideSampleRate: Double? = nil,
        overrideOutputPorts: [AVAudioSession.Port]? = nil
    ) {
        let session = AVAudioSession.sharedInstance()
        let snapshot = state.withLock { current in
            (current.closed, current.capture, current.delegate, current.onAudioEvent)
        }
        guard !snapshot.0, let capture = snapshot.1 else { return }
        let sampleRate = overrideSampleRate ?? session.sampleRate
        let outputs = overrideOutputPorts ?? session.currentRoute.outputs.map(\.portType)
        let action = VoiceAudioRoutePolicy.decide(
            reason: reason,
            currentSampleRate: sampleRate,
            activeSampleRate: capture.sampleRate,
            inputStatus: io.inputStatus.load(ordering: .relaxed),
            processingIsVoice: capture.processing == .voice,
            outputPorts: outputs
        )
        switch action {
        case .ignore:
            return
        case .restoreSpeakerAndReport:
            try? configure(session, processing: .voice, defaultToSpeaker: true)
            snapshot.3?("audio_route_changed", "reason=\(reason.rawValue) restore_speaker rate=\(Int(sampleRate))")
        case .report:
            snapshot.3?("audio_route_changed", "reason=\(reason.rawValue) rate=\(Int(sampleRate))")
        case let .rebuild(rebuildReason):
            rebuildUnit(reason: rebuildReason, session: session, forceReconfigure: false)
        }
    }

    func handleInterruption(type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        let session = AVAudioSession.sharedInstance()
        let snapshot = state.withLock { current in
            (current.closed, current.delegate, current.onAudioEvent, current.onInterruptionChanged, current.onAudioFailure)
        }
        guard !snapshot.0 else { return }
        switch type {
        case .began:
            let wasPlaying = io.playing.exchange(false, ordering: .acquiringAndReleasing)
            let wasRecording = io.recording.exchange(false, ordering: .acquiringAndReleasing)
            io.interrupted.store(true, ordering: .releasing)
            state.withLock { current in
                current.resumePlaying = current.resumePlaying || wasPlaying
                current.resumeRecording = current.resumeRecording || wasRecording
            }
            let stopWork = { [weak self] in
                guard let self else { return }
                let oldUnit = self.state.withLock { current -> VoiceAudioUnit? in
                    let unit = current.capture?.unit
                    return unit
                }
                snapshot.1?.notifyAudioInputInterrupted()
                snapshot.1?.notifyAudioOutputInterrupted()
                oldUnit?.stop()
            }
            if let delegate = snapshot.1 {
                delegate.dispatchSync(stopWork)
            } else {
                stopWork()
            }
            snapshot.2?("audio_interruption_began", "paused")
            snapshot.3?(true)

        case .ended:
            do {
                try reactivateAndRebuildAfterInterruption(session: session, shouldResume: shouldResume)
                snapshot.2?("audio_interruption_ended", shouldResume ? "resumed" : "restarted")
                snapshot.3?(false)
            } catch {
                io.interrupted.store(false, ordering: .releasing)
                snapshot.3?(false)
                snapshot.2?("audio_interruption_failed", error.localizedDescription)
                snapshot.4?("Voice audio could not resume after interruption: \(error.localizedDescription)")
            }

        @unknown default:
            break
        }
    }

    func handleMediaServicesReset() {
        let session = AVAudioSession.sharedInstance()
        rebuildUnit(reason: "media_services_reset", session: session, forceReconfigure: true)
    }

    private func reactivateAndRebuildAfterInterruption(session: AVAudioSession, shouldResume: Bool) throws {
        let (closed, existing) = state.withLock { ($0.closed, $0.capture) }
        guard !closed else { return }
        let processing = existing?.processing ?? .voice
        let useDefaultSpeaker = processing == .voice
        try configure(session, processing: processing, defaultToSpeaker: useDefaultSpeaker)
        try session.setActive(true)
        try performUnitRebuild(reason: shouldResume ? "interruption_resume" : "interruption_end", session: session)
        let (resumePlay, resumeRec) = state.withLock { current -> (Bool, Bool) in
            let pair = (current.resumePlaying, current.resumeRecording)
            current.resumePlaying = false
            current.resumeRecording = false
            return pair
        }
        io.interrupted.store(false, ordering: .releasing)
        if resumePlay {
            io.playing.store(true, ordering: .releasing)
        }
        if resumeRec {
            io.recording.store(true, ordering: .releasing)
        }
    }

    private func rebuildUnit(reason: String, session: AVAudioSession, forceReconfigure: Bool) {
        let callbacks = state.withLock { ($0.closed, $0.capture?.processing, $0.onAudioEvent, $0.onAudioFailure) }
        guard !callbacks.0 else { return }
        do {
            if forceReconfigure {
                let processing = callbacks.1 ?? .voice
                try configure(session, processing: processing, defaultToSpeaker: processing == .voice)
                try session.setActive(true)
            }
            try performUnitRebuild(reason: reason, session: session)
            let rate = Int(state.withLock { $0.capture?.sampleRate ?? 0 })
            callbacks.2?("audio_route_rebuilt", "reason=\(reason) rate=\(rate)")
        } catch {
            callbacks.2?("audio_rebuild_failed", "reason=\(reason) error=\(error.localizedDescription)")
            callbacks.3?("Voice audio route recovery failed: \(error.localizedDescription)")
        }
    }

    private func performUnitRebuild(reason: String, session: AVAudioSession) throws {
        let delegate = state.withLock { $0.delegate }
        var rebuildError: Error?
        let work = { [weak self] in
            guard let self else { return }
            let current = self.state.withLock { ($0.closed, $0.capture) }
            guard !current.0 else { return }
            let wasPlaying = self.io.playing.exchange(false, ordering: .acquiringAndReleasing)
            let wasRecording = self.io.recording.exchange(false, ordering: .acquiringAndReleasing)
            delegate?.notifyAudioInputInterrupted()
            delegate?.notifyAudioOutputInterrupted()
            current.1?.unit.stop()
            self.io.inputStatus.store(noErr, ordering: .relaxed)
            do {
                let (rebuilt, _) = try self.startCapture(session)
                let stillOpen = self.state.withLock { state -> Bool in
                    guard !state.closed else { return false }
                    state.capture = rebuilt
                    if let activeDelegate = state.delegate {
                        rebuilt.unit.bind(to: activeDelegate)
                    }
                    return true
                }
                if !stillOpen {
                    rebuilt.unit.stop()
                    return
                }
                delegate?.notifyAudioInputParametersChange()
                delegate?.notifyAudioOutputParametersChange()
                if !self.io.interrupted.load(ordering: .acquiring) {
                    if wasPlaying { self.io.playing.store(true, ordering: .releasing) }
                    if wasRecording { self.io.recording.store(true, ordering: .releasing) }
                }
            } catch {
                rebuildError = error
            }
        }
        if let delegate {
            delegate.dispatchSync(work)
        } else {
            work()
        }
        if let rebuildError {
            throw rebuildError
        }
    }

    static func monotonicUptimeMS() -> Int64 {
        Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000)
    }

    /// Exposed for deterministic unit testing of the pre-ready silence gate.
    static func applySilenceGate(to bufferList: inout AudioBufferList, gated: Bool) {
        guard gated, let samples = bufferList.mBuffers.mData, bufferList.mBuffers.mDataByteSize > 0 else {
            return
        }
        memset(samples, 0, Int(bufferList.mBuffers.mDataByteSize))
    }
}

private nonisolated final class VoiceAudioIOState: Sendable {
    let playing = Atomic(false)
    let recording = Atomic(false)
    let sendSilence = Atomic(true)
    let interrupted = Atomic(false)
    let inputStatus = Atomic<OSStatus>(noErr)
    let duckPlayoutUntilMS = Atomic<Int64>(0)
    let bargeInStartMS = Atomic<Int64>(0)
    let bargeInLastAudioMS = Atomic<Int64>(0)
}

private nonisolated struct VoiceAudioUnitFailure: LocalizedError {
    enum Step: Equatable {
        case setup(String)
        case start

        var name: String {
            switch self {
            case .setup(let name): name
            case .start: "AudioOutputUnitStart"
            }
        }
    }

    let unit: VoiceAudioUnit.Processing
    let step: Step
    let status: OSStatus

    var errorDescription: String? {
        "\(unit.rawValue) \(step.name) failed (\(SystemErrorText.audioStatus(status)))."
    }
}

/// Client-side format is signed mono PCM16 on both buses. Core Audio owns the
/// render buffer, and stopping the unit drains callbacks before disposal.
private nonisolated final class VoiceAudioUnit {
    enum Processing: String {
        case voice = "VoiceProcessingIO"
        case remote = "RemoteIO"

        var subtype: OSType { self == .voice ? kAudioUnitSubType_VoiceProcessingIO : kAudioUnitSubType_RemoteIO }
        var mode: AVAudioSession.Mode { self == .voice ? .voiceChat : .default }
    }

    private static let inputBus: UInt32 = 1
    private static let outputBus: UInt32 = 0
    private let processing: Processing
    private let unit: AudioUnit
    private let io: VoiceAudioIOState
    private var initialized = false
    // Published before ADM enables callbacks via atomic flags.
    private var deliver: RTCAudioDeviceDeliverRecordedDataBlock?
    private var playout: RTCAudioDeviceGetPlayoutDataBlock?

    init(processing: Processing, io: VoiceAudioIOState) throws {
        self.processing = processing
        self.io = io
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: processing.subtype,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw LiveVoiceError("\(processing.rawValue) AudioComponentFindNext failed.")
        }
        var instance: AudioUnit?
        let status = AudioComponentInstanceNew(component, &instance)
        guard status == noErr, let instance else {
            throw VoiceAudioUnitFailure(unit: processing, step: .setup("AudioComponentInstanceNew"), status: status)
        }
        unit = instance
    }

    func bind(to delegate: any RTCAudioDeviceDelegate) {
        deliver = delegate.deliverRecordedData
        playout = delegate.getPlayoutData
    }

    func start(sampleRate: Double, using startUnit: VoiceAudioDevice.StartUnit) throws {
        try configure(sampleRate: sampleRate)
        try check(AudioUnitInitialize(unit), .setup("AudioUnitInitialize"))
        initialized = true
        let status = startUnit(unit, processing.subtype)
        guard status == noErr else {
            stop()
            throw VoiceAudioUnitFailure(unit: processing, step: .start, status: status)
        }
    }

    func stop() {
        guard initialized else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        initialized = false
    }

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
    }

    private func configure(sampleRate: Double) throws {
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, Self.inputBus, UInt32(1), "EnableIO(input)")
        if processing == .voice {
            // Explicitly enable hardware AEC/NS and AGC on VoiceProcessingIO.
            try? set(kAUVoiceIOProperty_BypassVoiceProcessing, kAudioUnitScope_Global, Self.outputBus, UInt32(0), "BypassVoiceProcessing")
            try? set(kAUVoiceIOProperty_VoiceProcessingEnableAGC, kAudioUnitScope_Global, Self.outputBus, UInt32(1), "VoiceProcessingEnableAGC")
            let ducking = AUVoiceIOOtherAudioDuckingConfiguration(
                mEnableAdvancedDucking: false,
                mDuckingLevel: .min
            )
            try? set(kAUVoiceIOProperty_OtherAudioDuckingConfiguration, kAudioUnitScope_Global, Self.outputBus, ducking, "OtherAudioDucking")
        }
        let format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16,
            mReserved: 0
        )
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, Self.inputBus, format, "StreamFormat(input)")
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, Self.outputBus, format, "StreamFormat(output)")
        let context = Unmanaged.passUnretained(self).toOpaque()
        let input = AURenderCallbackStruct(inputProc: { context, flags, timestamp, _, frames, _ in
            Unmanaged<VoiceAudioUnit>.fromOpaque(context).takeUnretainedValue()
                .onInput(flags, timestamp, frames)
        }, inputProcRefCon: context)
        let output = AURenderCallbackStruct(inputProc: { context, flags, timestamp, bus, frames, data in
            guard let data else { return kAudio_ParamError }
            let driver = Unmanaged<VoiceAudioUnit>.fromOpaque(context).takeUnretainedValue()
            return driver.onOutput(flags, timestamp, bus, frames, data)
        }, inputProcRefCon: context)
        try set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, Self.inputBus, input, "SetInputCallback")
        try set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, Self.outputBus, output, "SetRenderCallback")
    }

    private func onOutput(
        _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        _ timestamp: UnsafePointer<AudioTimeStamp>,
        _ bus: UInt32,
        _ frames: UInt32,
        _ data: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        guard io.playing.load(ordering: .acquiring), let playout else {
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            if let samples = data.pointee.mBuffers.mData {
                memset(samples, 0, Int(data.pointee.mBuffers.mDataByteSize))
            }
            return noErr
        }
        let status = playout(flags, timestamp, Int(bus), frames, data)
        guard status == noErr else { return status }

        let nowMS = VoiceAudioDevice.monotonicUptimeMS()
        let bargeStart = io.bargeInStartMS.load(ordering: .acquiring)
        if bargeStart > 0, !flags.pointee.contains(.unitRenderAction_OutputIsSilence),
           Self.bufferContainsAudio(data.pointee.mBuffers) {
            io.bargeInLastAudioMS.store(nowMS, ordering: .releasing)
        }
        let duckUntil = io.duckPlayoutUntilMS.load(ordering: .acquiring)
        if duckUntil > 0, nowMS < duckUntil {
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            if let samples = data.pointee.mBuffers.mData {
                memset(samples, 0, Int(data.pointee.mBuffers.mDataByteSize))
            }
        }
        return noErr
    }

    private func onInput(
        _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        _ timestamp: UnsafePointer<AudioTimeStamp>,
        _ frames: UInt32
    ) -> OSStatus {
        var data = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 2, mData: nil)
        )
        let status = AudioUnitRender(unit, flags, timestamp, Self.inputBus, frames, &data)
        let hasSamples = data.mBuffers.mData != nil && data.mBuffers.mDataByteSize >= frames * 2
        let inputStatus = status == noErr && !hasSamples ? kAudio_ParamError : status
        io.inputStatus.store(inputStatus, ordering: .relaxed)
        guard inputStatus == noErr else { return inputStatus }
        guard io.recording.load(ordering: .acquiring), let deliver else { return noErr }
        if io.sendSilence.load(ordering: .acquiring) {
            VoiceAudioDevice.applySilenceGate(to: &data, gated: true)
        }
        return deliver(flags, timestamp, Int(Self.inputBus), frames, &data, nil, nil)
    }

    private static func bufferContainsAudio(_ buffer: AudioBuffer) -> Bool {
        guard let raw = buffer.mData, buffer.mDataByteSize >= 2 else { return false }
        let sampleCount = Int(buffer.mDataByteSize) / 2
        let samples = raw.assumingMemoryBound(to: Int16.self)
        // Sample sparsely across the frame to avoid scanning every sample on the RT thread.
        let step = max(1, sampleCount / 32)
        var index = 0
        while index < sampleCount {
            if abs(Int(samples[index])) > 64 {
                return true
            }
            index += step
        }
        return false
    }

    private func set<T>(
        _ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: UInt32,
        _ value: T, _ name: String
    ) throws {
        try withUnsafePointer(to: value) {
            try check(AudioUnitSetProperty(unit, property, scope, bus, $0, UInt32(MemoryLayout<T>.size)),
                      .setup("AudioUnitSetProperty(\(name))"))
        }
    }

    private func check(_ status: OSStatus, _ step: VoiceAudioUnitFailure.Step) throws {
        guard status == noErr else {
            throw VoiceAudioUnitFailure(unit: processing, step: step, status: status)
        }
    }
}
