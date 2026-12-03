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

/// Synthesizes a subtle, crisp ~88 ms rising harmonic Ready chime as mono PCM16
/// so `VoiceAudioUnit` can mix it lock-free directly onto the active output bus
/// (keeping `AVAudioSession` untouched and letting hardware AEC cancel it automatically).
nonisolated enum VoiceReadyChime {
    static let durationSeconds: Double = 0.088
    private static let peakAmplitude: Double = 0.12 // ~-18 dBFS: crisp and calm, never startling

    static func synthesize(sampleRate: Double) -> [Int16] {
        guard sampleRate >= 8_000, sampleRate.isFinite else { return [] }
        let frameCount = Int((sampleRate * durationSeconds).rounded())
        guard frameCount > 0 else { return [] }

        let twoPi = 2.0 * Double.pi
        let note1Freq = 659.25 // E5
        let note2Freq = 880.00 // A5 (warm ascending fourth)
        let note2Start = 0.032
        let scale = Double(Int16.max) * peakAmplitude

        var pcm = [Int16](repeating: 0, count: frameCount)
        for index in 0..<frameCount {
            let t = Double(index) / sampleRate
            var sample = 0.0

            if t < 0.056 {
                let env = envelope(time: t, attack: 0.004, decayRate: 58.0, end: 0.056, release: 0.012)
                sample += env * (0.85 * sin(twoPi * note1Freq * t) + 0.15 * sin(twoPi * note1Freq * 2.0 * t))
            }
            if t >= note2Start {
                let local = t - note2Start
                let duration = durationSeconds - note2Start
                let env = envelope(time: local, attack: 0.004, decayRate: 44.0, end: duration, release: 0.014)
                sample += env * (0.88 * sin(twoPi * note2Freq * local) + 0.12 * sin(twoPi * note2Freq * 2.0 * local))
            }

            let quantized = (sample * scale).rounded()
            pcm[index] = Int16(max(Double(Int16.min), min(Double(Int16.max), quantized)))
        }
        return pcm
    }

    /// Mixes the active chime slice into `buffer` in place with saturation clamping,
    /// returning the updated cursor (`-1` when playback finishes).
    static func mix(into buffer: AudioBuffer, samples chime: [Int16], cursor: Int) -> (nextCursor: Int, mixed: Bool) {
        guard cursor >= 0, cursor < chime.count,
              let raw = buffer.mData,
              buffer.mDataByteSize >= 2
        else { return (-1, false) }

        let destinationCount = Int(buffer.mDataByteSize) / 2
        let remaining = chime.count - cursor
        let toMix = min(destinationCount, remaining)
        guard toMix > 0 else { return (-1, false) }

        let destination = raw.assumingMemoryBound(to: Int16.self)
        for index in 0..<toMix {
            let sum = Int32(destination[index]) + Int32(chime[cursor + index])
            destination[index] = Int16(clamping: sum)
        }
        let next = cursor + toMix
        return (next >= chime.count ? -1 : next, true)
    }

    private static func envelope(time: Double, attack: Double, decayRate: Double, end: Double, release: Double) -> Double {
        guard time >= 0, time < end else { return 0 }
        let attackGain: Double
        if time < attack {
            attackGain = 0.5 - 0.5 * cos(Double.pi * time / attack)
        } else {
            attackGain = 1.0
        }
        let decayGain = exp(-decayRate * max(0, time - attack))
        let remaining = end - time
        let releaseGain: Double
        if remaining < release {
            releaseGain = 0.5 - 0.5 * cos(Double.pi * remaining / release)
        } else {
            releaseGain = 1.0
        }
        return attackGain * decayGain * releaseGain
    }
}

/// Sample-accurate linear gain ramp for click-free barge-in fade-out / fade-in
/// on the Core Audio render thread (no locks or allocations).
nonisolated struct VoicePlayoutEnvelope {
    private(set) var gain: Float = 1.0
    private let rampStep: Float

    init(sampleRate: Double, rampSeconds: Double = 0.018) {
        let frames = max(1.0, sampleRate * rampSeconds)
        self.rampStep = Float(1.0 / frames)
    }

    mutating func process(_ buffer: AudioBuffer, ducked: Bool) -> Bool {
        let target: Float = ducked ? 0.0 : 1.0
        guard let raw = buffer.mData, buffer.mDataByteSize >= 2 else {
            gain = target
            return ducked
        }
        if gain == 1.0 && target == 1.0 {
            return false
        }
        if gain == 0.0 && target == 0.0 {
            memset(raw, 0, Int(buffer.mDataByteSize))
            return true
        }
        let count = Int(buffer.mDataByteSize) / 2
        let samples = raw.assumingMemoryBound(to: Int16.self)
        var current = gain
        var allZero = true
        let step = target < current ? -rampStep : rampStep
        for index in 0..<count {
            if current != target {
                current += step
                if (step < 0 && current <= target) || (step > 0 && current >= target) {
                    current = target
                }
            }
            if current <= 0.0 {
                samples[index] = 0
            } else if current < 1.0 {
                let scaled = Int32((Float(samples[index]) * current).rounded())
                samples[index] = Int16(clamping: scaled)
                if samples[index] != 0 {
                    allZero = false
                }
            } else if samples[index] != 0 {
                allZero = false
            }
        }
        gain = current
        return allZero
    }
}

nonisolated final class VoiceAudioIOState: Sendable {
    let playing = Atomic(false)
    let recording = Atomic(false)
    let sendSilence = Atomic(true)
    let interrupted = Atomic(false)
    let inputStatus = Atomic<OSStatus>(noErr)
    let duckPlayoutUntilMS = Atomic<Int64>(0)
    let bargeInStartMS = Atomic<Int64>(0)
    let bargeInLastAudioMS = Atomic<Int64>(0)
    /// `-1` when idle; `0..<chime.count` while mixing the Ready earcon onto bus 0.
    let readyChimeCursor = Atomic<Int>(-1)
}

nonisolated struct VoiceAudioUnitFailure: LocalizedError {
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
nonisolated final class VoiceAudioUnit {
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
    private let bound = Atomic(false)
    private var initialized = false
    private var readyChimeSamples: [Int16] = []
    private var playoutEnvelope = VoicePlayoutEnvelope(sampleRate: 48_000)
    // Published once before `bound` flips true with release ordering.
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
        guard !bound.load(ordering: .acquiring) else { return }
        deliver = delegate.deliverRecordedData
        playout = delegate.getPlayoutData
        bound.store(true, ordering: .releasing)
    }

    func start(sampleRate: Double, using startUnit: VoiceAudioDevice.StartUnit) throws {
        readyChimeSamples = VoiceReadyChime.synthesize(sampleRate: sampleRate)
        playoutEnvelope = VoicePlayoutEnvelope(sampleRate: sampleRate)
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
        var isSilence = false
        if io.playing.load(ordering: .acquiring), bound.load(ordering: .acquiring), let playout {
            let status = playout(flags, timestamp, Int(bus), frames, data)
            guard status == noErr else { return status }

            let nowMS = VoiceAudioDevice.monotonicUptimeMS()
            let bargeStart = io.bargeInStartMS.load(ordering: .acquiring)
            if bargeStart > 0, !flags.pointee.contains(.unitRenderAction_OutputIsSilence),
               Self.bufferContainsAudio(data.pointee.mBuffers) {
                io.bargeInLastAudioMS.store(nowMS, ordering: .releasing)
            }
            let duckUntil = io.duckPlayoutUntilMS.load(ordering: .acquiring)
            let isDucked = duckUntil > 0 && nowMS < duckUntil
            if playoutEnvelope.process(data.pointee.mBuffers, ducked: isDucked) {
                isSilence = true
            }
        } else {
            Self.zeroBuffer(data.pointee.mBuffers)
            isSilence = true
        }

        let chimeCursor = io.readyChimeCursor.load(ordering: .acquiring)
        if chimeCursor >= 0 {
            let result = VoiceReadyChime.mix(
                into: data.pointee.mBuffers,
                samples: readyChimeSamples,
                cursor: chimeCursor
            )
            io.readyChimeCursor.store(result.nextCursor, ordering: .releasing)
            if result.mixed {
                isSilence = false
            }
        }

        if isSilence {
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
        } else {
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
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
        guard io.recording.load(ordering: .acquiring), bound.load(ordering: .acquiring), let deliver else { return noErr }
        if io.sendSilence.load(ordering: .acquiring) {
            VoiceAudioDevice.applySilenceGate(to: &data, gated: true)
        }
        return deliver(flags, timestamp, Int(Self.inputBus), frames, &data, nil, nil)
    }

    private static func zeroBuffer(_ buffer: AudioBuffer) {
        if let samples = buffer.mData, buffer.mDataByteSize > 0 {
            memset(samples, 0, Int(buffer.mDataByteSize))
        }
    }

    private static func bufferContainsAudio(_ buffer: AudioBuffer) -> Bool {
        guard let raw = buffer.mData, buffer.mDataByteSize >= 2 else { return false }
        let sampleCount = Int(buffer.mDataByteSize) / 2
        let samples = raw.assumingMemoryBound(to: Int16.self)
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
