@preconcurrency import AVFoundation
import Foundation
import Observation
import Speech
import UIKit

private struct ComposerDictationError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

struct ComposerDictationFragment: Sendable, Equatable {
    let text: String
    let isFinal: Bool
}

struct ComposerDictationTranscriptBuffer: Equatable {
    private(set) var finalized = ""
    private(set) var volatile = ""

    mutating func append(_ fragment: ComposerDictationFragment) {
        if fragment.isFinal {
            finalized += fragment.text
            volatile = ""
        } else {
            volatile = fragment.text
        }
    }

    var resolvedText: String {
        if volatile.trimmed.isEmpty {
            return finalized
        }
        if finalized.trimmed.isEmpty {
            return volatile
        }
        return ComposerDictation.inserting(volatile, into: finalized)
    }
}

@MainActor
protocol ComposerDictationEngine: AnyObject {
    func prepare(
        onPhaseChange: @escaping @MainActor (ComposerDictation.Phase) -> Void
    ) async throws -> AsyncThrowingStream<ComposerDictationFragment, Error>

    func startCapture(
        onLevel: @escaping @MainActor (Double) -> Void,
        onCaptureInterrupted: @escaping @MainActor (Error?) -> Void
    ) async throws

    func stopCapture()
    func finalize() async throws
    func cancel() async
}

struct ComposerDictationBackgroundTaskHandler {
    var begin: @MainActor (_ name: String, _ expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
    var end: @MainActor (UIBackgroundTaskIdentifier) -> Void

    static let live = ComposerDictationBackgroundTaskHandler(
        begin: { name, expiration in
            UIApplication.shared.beginBackgroundTask(withName: name) {
                Task { @MainActor in
                    expiration()
                }
            }
        },
        end: { identifier in
            UIApplication.shared.endBackgroundTask(identifier)
        }
    )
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
    @ObservationIgnored private let idleTimerGuard: IdleTimerGuard
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let makeEngine: @MainActor () -> any ComposerDictationEngine
    @ObservationIgnored private let backgroundTaskHandler: ComposerDictationBackgroundTaskHandler

    @ObservationIgnored private var idleTimerLease: IdleTimerGuard.Lease?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var activeEngine: (any ComposerDictationEngine)?
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var userCancelled = false
    @ObservationIgnored private var transcriptBuffer = ComposerDictationTranscriptBuffer()
    @ObservationIgnored private var captureError: String?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var finalizeTask: Task<Void, Never>?

    init(
        idleTimerGuard: IdleTimerGuard? = nil,
        notificationCenter: NotificationCenter = .default,
        backgroundTaskHandler: ComposerDictationBackgroundTaskHandler? = nil,
        makeEngine: (@MainActor () -> any ComposerDictationEngine)? = nil
    ) {
        self.idleTimerGuard = idleTimerGuard ?? .shared
        self.notificationCenter = notificationCenter
        self.backgroundTaskHandler = backgroundTaskHandler ?? .live
        self.makeEngine = makeEngine ?? { SpeechComposerDictationEngine() }
    }

    isolated deinit {
        run?.cancel()
        finalizeTask?.cancel()
        removeInterruptionObserver()
        activeEngine?.stopCapture()
        endBackgroundTask()
        idleTimerLease?.invalidate()
        idleTimerLease = nil
    }

    static func inserting(_ transcript: String, into text: String) -> String {
        let spoken = transcript.trimmed
        guard let first = spoken.first else { return text }
        guard let last = text.last, !last.isWhitespace, !"([{".contains(last), !",.;:!?)]}".contains(first) else {
            return text + spoken
        }
        return text + " " + spoken
    }

    func start(onComplete: @escaping @MainActor (String) -> Void) {
        guard phase == nil else { return }
        let runID = UUID()
        let engine = makeEngine()
        activeRunID = runID
        activeEngine = engine
        userCancelled = false
        transcriptBuffer = ComposerDictationTranscriptBuffer()
        captureError = nil
        phase = .starting
        level = 0
        error = nil
        idleTimerLease = idleTimerGuard.acquire()
        installInterruptionObserver(for: runID)
        run = Task { @MainActor [weak self] in
            await Self.runSession(
                owner: { [weak self] in self },
                runID: runID,
                engine: engine,
                onComplete: onComplete
            )
        }
    }

    /// Stops listening and transcribes what was said; before recording there is nothing to keep.
    /// Idempotent while already transcribing so backgrounding after an interruption never cancels.
    func finish() {
        switch phase {
        case .recording:
            beginFinalizing()
        case .transcribing, nil:
            return
        case .starting, .downloading:
            cancel()
        }
    }

    func cancel() {
        guard phase != nil else { return }
        userCancelled = true
        let engineToCancel = activeEngine
        reset()
        guard let engineToCancel else { return }
        Task { @MainActor in
            await engineToCancel.cancel()
        }
    }

    private func beginFinalizing() {
        guard phase == .recording, let engine = activeEngine, let runID = activeRunID else {
            cancel()
            return
        }
        phase = .transcribing
        level = 0
        beginBackgroundTask(for: runID)
        engine.stopCapture()
        finalizeTask?.cancel()
        finalizeTask = Task { @MainActor [weak self] in
            do {
                try await engine.finalize()
            } catch {
                guard let self, !Task.isCancelled, self.activeRunID == runID else { return }
                self.captureError = self.captureError ?? error.localizedDescription
                await engine.cancel()
            }
        }
    }

    private func enterRecording(for runID: UUID) -> Bool {
        guard activeRunID == runID else { return false }
        phase = .recording
        return true
    }

    private func completeRun(for runID: UUID, error: Error?, onComplete: (String) -> Void) {
        guard !userCancelled, activeRunID == runID else { return }
        let preserved = transcriptBuffer.resolvedText
        let failureMessage = captureError ?? error?.localizedDescription
        reset()
        if preserved.trimmed.isEmpty {
            self.error = failureMessage ?? "No speech was detected. Try again."
        } else {
            self.error = nil
            onComplete(preserved)
        }
    }

    private static func runSession(
        owner: @escaping @MainActor () -> ComposerDictation?,
        runID: UUID,
        engine: any ComposerDictationEngine,
        onComplete: @escaping @MainActor (String) -> Void
    ) async {
        do {
            let stream = try await engine.prepare { nextPhase in
                guard let dictation = owner(), dictation.activeRunID == runID else { return }
                dictation.phase = nextPhase
            }
            try Task.checkCancellation()
            guard owner()?.activeRunID == runID else {
                await engine.cancel()
                return
            }
            let collector = Task { @MainActor in
                for try await fragment in stream {
                    guard let dictation = owner(), dictation.activeRunID == runID else { break }
                    dictation.transcriptBuffer.append(fragment)
                }
            }
            defer {
                collector.cancel()
            }
            do {
                try await engine.startCapture(
                    onLevel: { level in
                        guard let dictation = owner(), dictation.activeRunID == runID, dictation.phase == .recording else { return }
                        dictation.level = level
                    },
                    onCaptureInterrupted: { failure in
                        guard let dictation = owner(), dictation.activeRunID == runID, dictation.phase == .recording else { return }
                        if let failure {
                            dictation.captureError = dictation.captureError ?? failure.localizedDescription
                        }
                        dictation.finish()
                    }
                )
                guard !Task.isCancelled, owner()?.enterRecording(for: runID) == true else {
                    throw CancellationError()
                }
                try await collector.value
            } catch {
                if owner()?.activeRunID == runID || owner() == nil {
                    await engine.cancel()
                }
                throw error
            }
            guard !Task.isCancelled else { return }
            owner()?.completeRun(for: runID, error: nil, onComplete: onComplete)
        } catch {
            guard !Task.isCancelled else { return }
            owner()?.completeRun(for: runID, error: error, onComplete: onComplete)
        }
    }

    private func installInterruptionObserver(for runID: UUID) {
        removeInterruptionObserver()
        interruptionObserver = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleAudioInterruption(typeRawValue: typeRaw, runID: runID)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleAudioInterruption(typeRawValue: typeRaw, runID: runID)
                }
            }
        }
    }

    private func removeInterruptionObserver() {
        if let interruptionObserver {
            notificationCenter.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
    }

    private func handleAudioInterruption(typeRawValue: UInt?, runID: UUID) {
        guard activeRunID == runID,
              phase == .recording,
              let typeRawValue,
              AVAudioSession.InterruptionType(rawValue: typeRawValue) == .began
        else { return }
        finish()
    }

    private func beginBackgroundTask(for runID: UUID) {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = backgroundTaskHandler.begin("ComposerDictationFinalize") { [weak self] in
            guard let self, self.activeRunID == runID else { return }
            self.handleBackgroundTaskExpiration(for: runID)
        }
    }

    private func handleBackgroundTaskExpiration(for runID: UUID) {
        guard activeRunID == runID else { return }
        let engine = activeEngine
        finalizeTask?.cancel()
        finalizeTask = nil
        endBackgroundTask()
        guard let engine else { return }
        Task { @MainActor in
            await engine.cancel()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        let identifier = backgroundTaskID
        backgroundTaskID = .invalid
        backgroundTaskHandler.end(identifier)
    }

    private func reset() {
        activeRunID = nil
        run?.cancel()
        run = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        removeInterruptionObserver()
        activeEngine?.stopCapture()
        activeEngine = nil
        endBackgroundTask()
        idleTimerLease?.invalidate()
        idleTimerLease = nil
        transcriptBuffer = ComposerDictationTranscriptBuffer()
        captureError = nil
        phase = nil
        level = 0
    }
}

@MainActor
private final class SpeechComposerDictationEngine: ComposerDictationEngine {
    private var engine: AVAudioEngine?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var configurationObserver: NSObjectProtocol?
    private var audioSessionActive = false

    isolated deinit {
        stopCapture()
    }

    func prepare(
        onPhaseChange: @escaping @MainActor (ComposerDictation.Phase) -> Void
    ) async throws -> AsyncThrowingStream<ComposerDictationFragment, Error> {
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
            onPhaseChange(.downloading)
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.transcriber = transcriber
        self.analyzer = analyzer
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await result in transcriber.results {
                        continuation.yield(ComposerDictationFragment(
                            text: String(result.text.characters),
                            isFinal: result.isFinal
                        ))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
            }
        }
    }

    func startCapture(
        onLevel: @escaping @MainActor (Double) -> Void,
        onCaptureInterrupted: @escaping @MainActor (Error?) -> Void
    ) async throws {
        guard let analyzer, let transcriber else {
            throw ComposerDictationError("On-device transcription is unavailable on this device.")
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ComposerDictationError("No usable microphone was found.")
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation()
        // Nothing below suspends, so a cancel finds capture either untouched or running.
        input = continuation
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        audioSessionActive = true
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: format)
        else {
            throw ComposerDictationError("No usable microphone was found.")
        }
        let tap = composerDictationTap(converter: converter) { result in
            switch result {
            case let .success(audio):
                continuation.yield(AnalyzerInput(buffer: audio.buffer))
                let level = audio.level
                Task { @MainActor in
                    onLevel(level)
                }
            case let .failure(failure):
                Task { @MainActor in
                    onCaptureInterrupted(failure)
                }
            }
        }
        node.installTap(onBus: 0, bufferSize: 4096, format: source, block: tap)
        engine.prepare()
        try engine.start()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleConfigurationChange(onCaptureInterrupted: onCaptureInterrupted)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleConfigurationChange(onCaptureInterrupted: onCaptureInterrupted)
                }
            }
        }
    }

    func stopCapture() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        input?.finish()
        input = nil
        if audioSessionActive {
            audioSessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func finalize() async throws {
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
    }

    func cancel() async {
        stopCapture()
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        transcriber = nil
    }

    private func handleConfigurationChange(onCaptureInterrupted: @escaping @MainActor (Error?) -> Void) {
        guard let engine, !engine.isRunning else { return }
        onCaptureInterrupted(nil)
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
