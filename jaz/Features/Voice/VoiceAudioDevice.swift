import AudioToolbox
import AVFAudio
import Foundation
import Synchronization
@preconcurrency import WebRTC

/// Starts a full-duplex unit before WebRTC attaches to it.
/// Once attached, the ADM owns the device's control calls.
nonisolated final class VoiceAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    typealias StartUnit = @Sendable (_ unit: AudioUnit, _ subtype: OSType) -> OSStatus

    private struct Capture {
        let unit: VoiceAudioUnit
        let processing: VoiceAudioUnit.Processing
        let sampleRate: Double
        let bufferDuration: TimeInterval
        let inputLatency: TimeInterval
        let outputLatency: TimeInterval
    }

    private let startUnit: StartUnit
    private let io = VoiceAudioIOState()
    private var capture: Capture?
    private let preparationClosed = Mutex(false)
    private let control = Mutex<(any RTCAudioDeviceDelegate)?>(nil)

    var inputFailure: String? {
        let status = io.inputStatus.load(ordering: .relaxed)
        return status == noErr ? nil : "AudioUnitRender(input) failed (\(SystemErrorText.audioStatus(status)))."
    }
    var isPlaying: Bool { io.playing.load(ordering: .relaxed) }
    var isRecording: Bool { io.recording.load(ordering: .relaxed) }
    var inputNumberOfChannels: Int { 1 }
    var outputNumberOfChannels: Int { 1 }
    var deviceInputSampleRate: Double { capture?.sampleRate ?? 0 }
    var deviceOutputSampleRate: Double { deviceInputSampleRate }
    var inputIOBufferDuration: TimeInterval { capture?.bufferDuration ?? 0 }
    var outputIOBufferDuration: TimeInterval { inputIOBufferDuration }
    var inputLatency: TimeInterval { capture?.inputLatency ?? 0 }
    var outputLatency: TimeInterval { capture?.outputLatency ?? 0 }
    var isInitialized: Bool { control.withLock { $0 != nil } }
    var isPlayoutInitialized: Bool { capture != nil }
    var isRecordingInitialized: Bool { capture != nil }

    init(startUnit: @escaping StartUnit = { unit, _ in AudioOutputUnitStart(unit) }) {
        self.startUnit = startUnit
    }

    func prepare() throws -> String {
        try preparationClosed.withLock { closed in
            guard !closed else { throw CancellationError() }
            if let capture { return capture.processing.rawValue }
            do {
                let prepared = try open(AVAudioSession.sharedInstance())
                capture = prepared
                return prepared.processing.rawValue
            } catch {
                throw LiveVoiceError("The microphone could not start: \(error.localizedDescription)")
            }
        }
    }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        // Hardware startup is checked before factory initialization. M158
        // treats a failure to bind the ADM as fatal.
        capture?.unit.bind(to: delegate)
        control.withLock { $0 = delegate }
        return true
    }

    private func open(_ session: AVAudioSession) throws -> Capture {
        try configure(session, processing: .voice)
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

    private func startCapture(_ session: AVAudioSession) throws -> Capture {
        do {
            return try startUnit(.voice, session: session)
        } catch let failure as VoiceAudioUnitFailure
            where failure.step == .start && failure.status == AVAudioSession.ErrorCode.unspecified.rawValue {
            do {
                try configure(session, processing: .remote)
                return try startUnit(.remote, session: session)
            } catch {
                throw LiveVoiceError("\(error.localizedDescription) Initial attempt: \(failure.localizedDescription)")
            }
        }
    }

    private func configure(_ session: AVAudioSession, processing: VoiceAudioUnit.Processing) throws {
        do {
            try session.setCategory(.playAndRecord, mode: processing.mode, options: [.allowBluetoothHFP])
        } catch {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession.setCategory failed: \(SystemErrorText.describing(error))")
        }
    }

    private func startUnit(_ processing: VoiceAudioUnit.Processing, session: AVAudioSession) throws -> Capture {
        // Use speakerphone when iOS picked the receiver. The override resets
        // on route changes so an attached headset can take over.
        if session.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
            try? session.overrideOutputAudioPort(.speaker)
        }
        let sampleRate = session.sampleRate
        guard session.isInputAvailable, sampleRate > 0 else {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession input route is unavailable.")
        }
        let audioUnit = try VoiceAudioUnit(processing: processing, io: io)
        try audioUnit.start(sampleRate: sampleRate, using: startUnit)
        return Capture(
            unit: audioUnit, processing: processing, sampleRate: sampleRate, bufferDuration: session.ioBufferDuration,
            inputLatency: session.inputLatency, outputLatency: session.outputLatency
        )
    }

    func terminateDevice() -> Bool {
        stopIO()
        control.withLock { $0 = nil }
        return true
    }

    @MainActor
    func close() {
        // Wait for an in-progress AudioUnitStart before another call can own AVAudioSession.
        preparationClosed.withLock { $0 = true }
        if let delegate = control.withLock({ $0 }) {
            delegate.dispatchSync { self.stopIO() }
        } else {
            stopIO()
        }
    }

    private func stopIO() {
        guard let capture else { return }
        io.playing.store(false, ordering: .relaxed)
        io.recording.store(false, ordering: .relaxed)
        capture.unit.stop()
        self.capture = nil
        deactivate(AVAudioSession.sharedInstance())
    }

    private func deactivate(_ session: AVAudioSession) {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func initializePlayout() -> Bool { isPlayoutInitialized }
    func initializeRecording() -> Bool { isRecordingInitialized }

    func startPlayout() -> Bool {
        guard isPlayoutInitialized else { return false }
        io.playing.store(true, ordering: .releasing)
        return true
    }

    func startRecording() -> Bool {
        guard isRecordingInitialized else { return false }
        io.recording.store(true, ordering: .releasing)
        return true
    }

    func stopPlayout() -> Bool {
        io.playing.store(false, ordering: .relaxed)
        return true
    }

    func stopRecording() -> Bool {
        io.recording.store(false, ordering: .relaxed)
        return true
    }
}

private nonisolated final class VoiceAudioIOState: Sendable {
    let playing = Atomic(false)
    let recording = Atomic(false)
    let inputStatus = Atomic<OSStatus>(noErr)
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
    // Published once, before the ADM enables the callbacks through the flags.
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
            guard driver.io.playing.load(ordering: .acquiring), let playout = driver.playout else {
                flags.pointee.insert(.unitRenderAction_OutputIsSilence)
                if let samples = data.pointee.mBuffers.mData {
                    memset(samples, 0, Int(data.pointee.mBuffers.mDataByteSize))
                }
                return noErr
            }
            return playout(flags, timestamp, Int(bus), frames, data)
        }, inputProcRefCon: context)
        try set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, Self.inputBus, input, "SetInputCallback")
        try set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, Self.outputBus, output, "SetRenderCallback")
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
        return deliver(flags, timestamp, Int(Self.inputBus), frames, &data, nil, nil)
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
