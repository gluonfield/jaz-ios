import AudioToolbox
import AVFAudio
import Foundation
import Synchronization
@preconcurrency import WebRTC

/// Starts a full-duplex unit before WebRTC attaches to it.
/// Once attached, the ADM owns the device's control calls.
nonisolated final class VoiceAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    typealias StartUnit = @Sendable (_ unit: AudioUnit, _ subtype: OSType) -> OSStatus

    private let startUnit: StartUnit
    private let io = VoiceAudioIOState()
    private var driver: VoiceAudioUnit?
    private var sessionActive = false
    private(set) var deviceInputSampleRate: Double = 0
    private(set) var inputIOBufferDuration: TimeInterval = 0
    private(set) var inputLatency: TimeInterval = 0
    private(set) var outputLatency: TimeInterval = 0
    private let control = Mutex<(any RTCAudioDeviceDelegate)?>(nil)

    var inputFailure: String? {
        let status = io.inputStatus.load(ordering: .relaxed)
        return status == noErr ? nil : "AudioUnitRender(input) failed (\(SystemErrorText.audioStatus(status)))."
    }
    var isPlaying: Bool { io.playing.load(ordering: .relaxed) }
    var isRecording: Bool { io.recording.load(ordering: .relaxed) }
    var inputNumberOfChannels: Int { 1 }
    var outputNumberOfChannels: Int { 1 }
    var deviceOutputSampleRate: Double { deviceInputSampleRate }
    var outputIOBufferDuration: TimeInterval { inputIOBufferDuration }
    var isInitialized: Bool { control.withLock { $0 != nil } }
    var isPlayoutInitialized: Bool { driver != nil }
    var isRecordingInitialized: Bool { driver != nil }

    init(startUnit: @escaping StartUnit = { unit, _ in AudioOutputUnitStart(unit) }) {
        self.startUnit = startUnit
    }

    func prepare() throws {
        guard driver == nil else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            driver = try open(session, processing: .voice)
        } catch let original as VoiceAudioUnitFailure where original.canUseRemoteIO {
            do {
                driver = try open(session, processing: .remote)
            } catch {
                stopIO()
                throw LiveVoiceError("The microphone could not start: \(error.localizedDescription) Initial attempt: \(original.localizedDescription)")
            }
        } catch {
            stopIO()
            throw LiveVoiceError("The microphone could not start: \(error.localizedDescription)")
        }
    }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        // Hardware startup is checked before factory initialization. M158
        // treats a failure to bind the ADM as fatal.
        control.withLock { $0 = delegate }
        driver?.bind(to: delegate)
        return true
    }

    private func open(
        _ session: AVAudioSession,
        processing: VoiceAudioUnit.Processing
    ) throws -> VoiceAudioUnit {
        do {
            // Keep iOS's negotiated route and hardware preferences. The unit
            // uses the active sample rate instead of requesting 48 kHz.
            try session.setCategory(.playAndRecord, mode: processing.mode, options: [.allowBluetoothHFP])
        } catch {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession.setCategory failed: \(SystemErrorText.describing(error))")
        }
        if !sessionActive {
            do {
                try session.setActive(true)
                sessionActive = true
            } catch {
                throw LiveVoiceError("\(processing.rawValue) AVAudioSession.setActive(true) failed: \(SystemErrorText.describing(error))")
            }
        }
        // Use speakerphone when iOS picked the receiver. The override resets
        // on route changes so an attached headset can take over.
        if session.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
            try? session.overrideOutputAudioPort(.speaker)
        }
        guard session.isInputAvailable, session.sampleRate > 0 else {
            throw LiveVoiceError("\(processing.rawValue) AVAudioSession input route is unavailable.")
        }
        deviceInputSampleRate = session.sampleRate
        inputIOBufferDuration = session.ioBufferDuration
        inputLatency = session.inputLatency
        outputLatency = session.outputLatency
        let audioUnit = try VoiceAudioUnit(processing: processing, io: io)
        do {
            try audioUnit.start(sampleRate: deviceInputSampleRate, using: startUnit)
        } catch {
            audioUnit.stop()
            throw error
        }
        return audioUnit
    }

    func terminateDevice() -> Bool {
        stopIO()
        control.withLock { $0 = nil }
        return true
    }

    func close() {
        if let delegate = control.withLock({ $0 }) {
            delegate.dispatchSync { self.stopIO() }
        } else {
            stopIO()
        }
    }

    private func stopIO() {
        io.playing.store(false, ordering: .relaxed)
        io.recording.store(false, ordering: .relaxed)
        driver?.stop()
        driver = nil
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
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
    let unit: String
    let step: String
    let status: OSStatus

    var canUseRemoteIO: Bool {
        unit == "VoiceProcessingIO" && step == "AudioOutputUnitStart"
            && status == AVAudioSession.ErrorCode.unspecified.rawValue
    }

    var errorDescription: String? {
        "\(unit) \(step) failed (\(SystemErrorText.audioStatus(status)))."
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
            throw VoiceAudioUnitFailure(unit: processing.rawValue, step: "AudioComponentInstanceNew", status: status)
        }
        unit = instance
    }

    func bind(to delegate: any RTCAudioDeviceDelegate) {
        deliver = delegate.deliverRecordedData
        playout = delegate.getPlayoutData
    }

    func start(sampleRate: Double, using startUnit: VoiceAudioDevice.StartUnit) throws {
        try configure(sampleRate: sampleRate)
        try check(AudioUnitInitialize(unit), "AudioUnitInitialize")
        initialized = true
        try check(startUnit(unit, processing.subtype), "AudioOutputUnitStart")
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
                      "AudioUnitSetProperty(\(name))")
        }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else {
            throw VoiceAudioUnitFailure(unit: processing.rawValue, step: step, status: status)
        }
    }
}
