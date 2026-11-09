@preconcurrency import AVFoundation
import Observation
import Speech
import SwiftUI

/// What the composer's main button does for the current draft.
enum ComposerPrimaryAction: Equatable {
    case stop
    case voice
    case send

    static func resolve(running: Bool, hasContent: Bool, voiceAvailable: Bool) -> ComposerPrimaryAction {
        if hasContent {
            return .send
        }
        if running {
            return .stop
        }
        return voiceAvailable ? .voice : .send
    }
}

private struct ComposerDictationError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// Records one utterance and transcribes it on the device into the draft.
/// Separate from voice mode: nothing reaches the agent until the user sends.
@MainActor
@Observable
final class ComposerDictation {
    enum Phase {
        case starting
        case downloading
        case recording
        case transcribing
    }

    private(set) var phase: Phase?
    private(set) var level: Double = 0
    var error: String?

    // Created per recording: SwiftUI re-runs a @State initializer on every parent render.
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var capturing = false

    static func inserting(_ transcript: String, into text: String) -> String {
        let spoken = transcript.trimmed
        guard let first = spoken.first else { return text }
        guard let last = text.last, !last.isWhitespace, !"([{".contains(last), !",.;:!?)]}".contains(first) else {
            return text + spoken
        }
        return text + " " + spoken
    }

    func start(onComplete: @escaping (String) -> Void) {
        guard phase == nil else { return }
        phase = .starting
        level = 0
        error = nil
        run = Task {
            do {
                let text = try await transcribe()
                guard !Task.isCancelled else { return }
                reset()
                if text.trimmed.isEmpty {
                    error = error ?? "No speech was detected. Try again."
                } else {
                    onComplete(text)
                }
            } catch {
                guard !Task.isCancelled else {
                    if run == nil {
                        stopCapture()
                    }
                    return
                }
                reset()
                self.error = error.localizedDescription
            }
        }
    }

    /// Stops listening and transcribes what was said so far.
    func finish() {
        guard phase == .recording, let analyzer else {
            cancel()
            return
        }
        phase = .transcribing
        stopCapture()
        Task {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                self.error = error.localizedDescription
                await analyzer.cancelAndFinishNow()
            }
        }
    }

    func cancel() {
        guard phase != nil else { return }
        let analyzer = analyzer
        run?.cancel()
        reset()
        Task {
            await analyzer?.cancelAndFinishNow()
        }
    }

    private func reset() {
        stopCapture()
        run = nil
        analyzer = nil
        phase = nil
        level = 0
    }

    private func transcribe() async throws -> String {
        guard SpeechTranscriber.isAvailable else {
            throw ComposerDictationError("On-device transcription is unavailable on this device.")
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else {
            throw ComposerDictationError("On-device transcription does not support this device's language.")
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw ComposerDictationError("Allow microphone access for Jaz in Settings.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            phase = .downloading
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let results = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        defer {
            results.cancel()
        }
        do {
            try await record(using: analyzer, transcriber: transcriber)
            return try await results.value
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private func record(using analyzer: SpeechAnalyzer, transcriber: SpeechTranscriber) async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let converter = AVAudioConverter(from: source, to: format)
        else {
            throw ComposerDictationError("No usable microphone was found.")
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation()
        let tap = composerDictationTap(converter: converter) { [weak self] result in
            switch result {
            case let .success(audio):
                continuation.yield(AnalyzerInput(buffer: audio.buffer))
                let level = audio.level
                Task { @MainActor in
                    self?.level = level
                }
            case let .failure(failure):
                continuation.finish()
                let message = failure.localizedDescription
                Task { @MainActor in
                    self?.error = message
                }
            }
        }
        node.installTap(onBus: 0, bufferSize: 4096, format: source, block: tap)
        capturing = true
        engine.prepare()
        try engine.start()
        phase = .recording
    }

    private func stopCapture() {
        if capturing {
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            capturing = false
        }
        engine = nil
        input?.finish()
        input = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private nonisolated struct ComposerDictationAudio {
    let buffer: AVAudioPCMBuffer
    let level: Double
}

/// Runs on the audio thread, so it must not inherit main-actor isolation.
private nonisolated func composerDictationTap(
    converter: AVAudioConverter,
    consume: @escaping @Sendable (Result<ComposerDictationAudio, Error>) -> Void
) -> AVAudioNodeTapBlock {
    let format = converter.outputFormat
    let source = converter.inputFormat
    return { buffer, _ in
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * format.sampleRate / source.sampleRate)) + 1
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            consume(.failure(NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_MemFullError))))
            return
        }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if let error {
            consume(.failure(error))
            return
        }
        guard converted.frameLength > 0 else { return }
        var energy: Float = 0
        if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            for index in 0..<Int(buffer.frameLength) {
                energy += samples[index] * samples[index]
            }
            energy /= Float(buffer.frameLength)
        }
        consume(.success(ComposerDictationAudio(buffer: converted, level: Double(min(1, energy.squareRoot())))))
    }
}

/// Replaces the composer's row while dictating: cancel, progress, finish.
struct ComposerDictationControls: View {
    var dictation: ComposerDictation

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        switch dictation.phase {
        case .downloading:
            "Downloading speech model…"
        case .transcribing:
            "Transcribing…"
        default:
            "Starting dictation…"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: dictation.cancel) {
                Image(systemName: "xmark")
                    .font(.jazSystem(18, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Cancel dictation")

            Group {
                if dictation.phase == .recording {
                    meter
                } else {
                    Text(label)
                        .font(.jazSystem(15))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)

            Button(action: dictation.finish) {
                Group {
                    if dictation.phase == .recording {
                        Image(systemName: "square.fill")
                            .font(.jazSystem(12, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                    } else {
                        ProgressView()
                            .tint(JazTheme.bg)
                    }
                }
                .frame(width: 36, height: 36)
                .background(Circle().fill(JazTheme.ink))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(dictation.phase != .recording)
            .accessibilityLabel("Finish dictation")
        }
    }

    private var meter: some View {
        HStack(spacing: 3) {
            ForEach(0..<9, id: \.self) { index in
                Capsule()
                    .fill(JazTheme.ink)
                    .frame(width: 3, height: 4 + min(1, dictation.level * 6) * CGFloat(24 - abs(4 - index) * 4))
            }
        }
        .frame(height: 32)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: dictation.level)
        .accessibilityLabel("Listening")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
