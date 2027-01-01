@preconcurrency import AVFoundation
import Foundation
import Observation
import Synchronization
import TinyASR
import UIKit

private nonisolated struct ComposerDictationError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }

    /// Names the step that failed and keeps the system's own error with its
    /// code, since that code is the only account iOS gives of a refusal.
    init(_ step: String, _ error: any Error) {
        errorDescription = "\(step) \(SystemErrorText.describing(error))"
    }
}

nonisolated struct ComposerDictationFragment: Sendable, Equatable {
    let text: String
    let isFinal: Bool
    var liveEnding = ""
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
    private(set) var preview = DictationPreview()
    enum Disposition: Equatable { case draft, recoveredDraft, send }
    private(set) var sendRequested = false
    var error: String?

    // Created per recording: SwiftUI re-runs a @State initializer on every parent render.
    @ObservationIgnored private let idleTimerGuard: IdleTimerGuard
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let backgroundTaskHandler: ComposerDictationBackgroundTaskHandler
    @ObservationIgnored private let makeEngine: @MainActor () -> any ComposerDictationEngine
    @ObservationIgnored private var activeRun: ActiveRun?

    init(
        idleTimerGuard: IdleTimerGuard? = nil,
        notificationCenter: NotificationCenter = .default,
        backgroundTaskHandler: ComposerDictationBackgroundTaskHandler? = nil,
        makeEngine: (@MainActor () -> any ComposerDictationEngine)? = nil
    ) {
        self.idleTimerGuard = idleTimerGuard ?? .shared
        self.notificationCenter = notificationCenter
        self.backgroundTaskHandler = backgroundTaskHandler ?? .live
        self.makeEngine = makeEngine ?? { TinyASRComposerDictationEngine() }
    }

    isolated deinit {
        activeRun?.tearDown(cancelEngine: true)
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
        startWithDisposition { text, _ in onComplete(text) }
    }

    func startWithDisposition(onComplete: @escaping @MainActor (String, Disposition) -> Void) {
        guard phase == nil else { return }
        phase = .starting
        sendRequested = false
        level = 0
        preview = DictationPreview()
        error = nil
        let run = ActiveRun(
            owner: self,
            engine: makeEngine(),
            idleTimerLease: idleTimerGuard.acquire(),
            notificationCenter: notificationCenter,
            backgroundTaskHandler: backgroundTaskHandler,
            onComplete: onComplete
        )
        activeRun = run
        run.start()
    }

    func finishAndSend() {
        guard phase == .recording else { return }
        sendRequested = true
        finish()
    }

    /// Stops listening and transcribes what was said; before recording there is nothing to keep.
    /// Idempotent while already transcribing so backgrounding after an interruption never cancels.
    func finish() {
        switch phase {
        case .recording:
            activeRun?.finish()
        case .transcribing, nil:
            return
        case .starting, .downloading:
            cancel()
        }
    }

    func cancel() {
        sendRequested = false
        guard phase != nil else { return }
        let cancelled = activeRun
        activeRun = nil
        phase = nil
        level = 0
        preview = DictationPreview()
        cancelled?.tearDown(cancelEngine: true)
    }

    fileprivate func isCurrent(_ run: ActiveRun) -> Bool {
        activeRun === run
    }

    fileprivate func updatePhase(_ next: Phase, from run: ActiveRun) {
        guard activeRun === run else { return }
        phase = next
        if next != .recording {
            level = 0
        }
    }

    fileprivate func enterRecording(from run: ActiveRun) -> Bool {
        guard activeRun === run else { return false }
        phase = .recording
        return true
    }

    fileprivate func updateLevel(_ value: Double, from run: ActiveRun) {
        guard activeRun === run, phase == .recording else { return }
        level = value
    }

    fileprivate func updatePreview(_ text: String, ending: String, from run: ActiveRun) {
        guard activeRun === run else { return }
        preview = DictationPreview(text: text, ending: ending, previous: preview.text)
    }

    fileprivate func complete(
        _ run: ActiveRun,
        preserved: String,
        failureMessage: String?,
        onComplete: @MainActor (String, Disposition) -> Void
    ) {
        guard activeRun === run else { return }
        activeRun = nil
        phase = nil
        level = 0
        preview = DictationPreview()
        run.tearDown(cancelEngine: false)
        // A partial transcript recovered after a failure is only safe as a draft.
        let disposition: Disposition = failureMessage != nil ? .recoveredDraft : (sendRequested ? .send : .draft)
        sendRequested = false
        if preserved.trimmed.isEmpty {
            error = failureMessage
        } else {
            error = nil
            onComplete(preserved, disposition)
        }
    }
}

/// Owns all transient resources for one dictation attempt. Keeping a weak reference
/// back to `ComposerDictation` ensures dropping the controller cancels and releases
/// the idle timer immediately instead of retaining across async suspension points.
@MainActor
private final class ActiveRun {
    private weak var owner: ComposerDictation?
    private let engine: any ComposerDictationEngine
    private let notificationCenter: NotificationCenter
    private let backgroundTaskHandler: ComposerDictationBackgroundTaskHandler
    private let onComplete: @MainActor (String, ComposerDictation.Disposition) -> Void

    private var idleTimerLease: IdleTimerGuard.Lease?
    private var interruptionObserver: NSObjectProtocol?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var transcriptBuffer = ComposerDictationTranscriptBuffer()
    private var captureError: String?
    private var runTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?
    private var tornDown = false

    init(
        owner: ComposerDictation,
        engine: any ComposerDictationEngine,
        idleTimerLease: IdleTimerGuard.Lease,
        notificationCenter: NotificationCenter,
        backgroundTaskHandler: ComposerDictationBackgroundTaskHandler,
        onComplete: @escaping @MainActor (String, ComposerDictation.Disposition) -> Void
    ) {
        self.owner = owner
        self.engine = engine
        self.idleTimerLease = idleTimerLease
        self.notificationCenter = notificationCenter
        self.backgroundTaskHandler = backgroundTaskHandler
        self.onComplete = onComplete
    }

    isolated deinit {
        tearDown(cancelEngine: false)
    }

    func start() {
        interruptionObserver = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            dispatchOnMainActor { [weak self] in
                self?.handleAudioInterruption(typeRawValue: typeRaw)
            }
        }
        runTask = Task { @MainActor [weak self] in
            await self?.drive()
        }
    }

    func finish() {
        guard !tornDown, let owner, owner.isCurrent(self), owner.phase == .recording else { return }
        owner.updatePhase(.transcribing, from: self)
        beginBackgroundTask()
        engine.stopCapture()
        finalizeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await engine.finalize()
            } catch {
                guard !Task.isCancelled, !tornDown else { return }
                captureError = captureError ?? error.localizedDescription
                await engine.cancel()
            }
        }
    }

    func tearDown(cancelEngine: Bool) {
        guard !tornDown else { return }
        tornDown = true
        runTask?.cancel()
        runTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        if let interruptionObserver {
            notificationCenter.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        engine.stopCapture()
        endBackgroundTask()
        idleTimerLease?.invalidate()
        idleTimerLease = nil
        if cancelEngine {
            let engine = self.engine
            Task { @MainActor in
                await engine.cancel()
            }
        }
    }

    private func drive() async {
        do {
            let stream = try await engine.prepare { [weak self] nextPhase in
                guard let self, !tornDown else { return }
                owner?.updatePhase(nextPhase, from: self)
            }
            try Task.checkCancellation()
            guard !tornDown, owner?.isCurrent(self) == true else {
                await engine.cancel()
                return
            }
            let collector = Task { @MainActor [weak self] in
                for try await fragment in stream {
                    guard let self, !tornDown else { break }
                    transcriptBuffer.append(fragment)
                    owner?.updatePreview(transcriptBuffer.resolvedText, ending: fragment.liveEnding, from: self)
                }
            }
            defer {
                collector.cancel()
            }
            do {
                try await engine.startCapture(
                    onLevel: { [weak self] level in
                        guard let self, !tornDown else { return }
                        owner?.updateLevel(level, from: self)
                    },
                    onCaptureInterrupted: { [weak self] failure in
                        guard let self, !tornDown else { return }
                        if let failure {
                            captureError = captureError ?? failure.localizedDescription
                        }
                        finish()
                    }
                )
                guard !Task.isCancelled, !tornDown, owner?.enterRecording(from: self) == true else {
                    throw CancellationError()
                }
                try await collector.value
            } catch {
                if !tornDown {
                    await engine.cancel()
                }
                throw error
            }
            deliverCompletion(error: nil)
        } catch {
            deliverCompletion(error: error)
        }
    }

    private func deliverCompletion(error: Error?) {
        guard !Task.isCancelled, !tornDown, let owner else { return }
        if error is CancellationError, owner.phase == .downloading {
            owner.cancel()
            return
        }
        // An empty final pass must not authorize sending the last live guess.
        let unfinished = transcriptBuffer.volatile.trimmed.isEmpty ? nil : "Dictation did not finish."
        owner.complete(
            self,
            preserved: transcriptBuffer.resolvedText,
            failureMessage: captureError ?? error?.localizedDescription ?? unfinished,
            onComplete: onComplete
        )
    }

    private func handleAudioInterruption(typeRawValue: UInt?) {
        guard !tornDown,
              owner?.phase == .recording,
              let typeRawValue,
              AVAudioSession.InterruptionType(rawValue: typeRawValue) == .began
        else { return }
        finish()
    }

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = backgroundTaskHandler.begin("ComposerDictationFinalize") { [weak self] in
            self?.handleBackgroundTaskExpiration()
        }
    }

    private func handleBackgroundTaskExpiration() {
        guard !tornDown else { return }
        captureError = captureError ?? "Dictation ran out of background time."
        finalizeTask?.cancel()
        finalizeTask = nil
        endBackgroundTask()
        let engine = self.engine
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
}

struct DictationAudioSession {
    struct Configuration: Equatable {
        var category: AVAudioSession.Category
        var mode: AVAudioSession.Mode
        var options: AVAudioSession.CategoryOptions
    }

    static let primary = Configuration(
        category: .playAndRecord,
        mode: .default,
        options: [.allowBluetoothHFP, .defaultToSpeaker]
    )

    static let mixable = Configuration(
        category: .playAndRecord,
        mode: .default,
        options: [.allowBluetoothHFP, .defaultToSpeaker, .mixWithOthers]
    )

    var setCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions) throws -> Void
    var setActive: (Bool, AVAudioSession.SetActiveOptions) throws -> Void

    static let live = DictationAudioSession(
        setCategory: { category, mode, options in
            try AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: options)
        },
        setActive: { active, options in
            try AVAudioSession.sharedInstance().setActive(active, options: options)
        }
    )

    /// Activates recording audio cleanly in foreground or background.
    /// Uses `.playAndRecord` (matching `VoiceAudioDevice`) so Bluetooth HFP works
    /// and a mixable retry avoids `cannotInterruptOthers` (`'!int'`, 560557684)
    /// when iOS refuses a non-mixable background activation.
    func activate() throws {
        do {
            try setCategory(Self.primary.category, Self.primary.mode, Self.primary.options)
            try setActive(true, [])
        } catch let error as NSError where Self.shouldRetryMixable(error) {
            try? setActive(false, [])
            try setCategory(Self.mixable.category, Self.mixable.mode, Self.mixable.options)
            try setActive(true, [])
        }
    }

    func deactivate() {
        try? setActive(false, .notifyOthersOnDeactivation)
    }

    static func shouldRetryMixable(_ error: NSError) -> Bool {
        guard error.domain == NSOSStatusErrorDomain else { return false }
        return error.code == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
            || error.code == AVAudioSession.ErrorCode.unspecified.rawValue
    }
}

@MainActor
private final class TinyASRComposerDictationEngine: ComposerDictationEngine {
    private let audioSession: DictationAudioSession
    private let modelStore: TinyASRModelStore
    private let requestRecordPermission: @MainActor () async -> Bool
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var audioSessionActive = false
    private var worker: TinyASRWorker?
    private var continuation: AsyncThrowingStream<ComposerDictationFragment, Error>.Continuation?

    init(
        audioSession: DictationAudioSession = .live,
        modelStore: TinyASRModelStore = .shared,
        requestRecordPermission: (@MainActor () async -> Bool)? = nil
    ) {
        self.audioSession = audioSession
        self.modelStore = modelStore
        self.requestRecordPermission = requestRecordPermission ?? {
            let status = AVAudioApplication.shared.recordPermission
            if status == .undetermined {
                return await AVAudioApplication.requestRecordPermission()
            }
            return status == .granted
        }
    }

    isolated deinit {
        stopCapture()
    }

    func prepare(
        onPhaseChange: @escaping @MainActor (ComposerDictation.Phase) -> Void
    ) async throws -> AsyncThrowingStream<ComposerDictationFragment, Error> {
        guard await requestRecordPermission() else {
            throw ComposerDictationError("Allow microphone access for Jaz in Settings.")
        }
        try Task.checkCancellation()
        let ready = try await modelStore.ensureSelectedReady {
            onPhaseChange(.downloading)
        }
        try Task.checkCancellation()
        onPhaseChange(.starting)
        do {
            try audioSession.activate()
        } catch {
            throw ComposerDictationError("The microphone could not open:", error)
        }
        audioSessionActive = true
        do {
            let worker = try await Task.detached(priority: .userInitiated) {
                try TinyASRWorker(
                    modelURL: ready.modelURL,
                    vadURL: ready.vadURL,
                    lang: ready.lang
                )
            }.value
            try Task.checkCancellation()
            self.worker = worker
            return AsyncThrowingStream { continuation in
                self.continuation = continuation
                continuation.onTermination = { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.continuation = nil
                    }
                }
            }
        } catch {
            stopCapture()
            worker = nil
            throw error
        }
    }

    func startCapture(
        onLevel: @escaping @MainActor (Double) -> Void,
        onCaptureInterrupted: @escaping @MainActor (Error?) -> Void
    ) async throws {
        guard let worker else {
            throw ComposerDictationError("Transcription is unavailable.")
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw ComposerDictationError("No usable microphone was found.")
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: format)
        else {
            throw ComposerDictationError("No usable microphone was found.")
        }
        let tap = composerDictationTap(converter: converter) { [weak self, weak worker] result in
            switch result {
            case let .success(audio):
                if let ptr = audio.buffer.floatChannelData?[0], audio.buffer.frameLength > 0 {
                    let samples = Array(UnsafeBufferPointer(start: ptr, count: Int(audio.buffer.frameLength)))
                    worker?.enqueue(samples) { [weak self] partial in
                        Task { @MainActor [weak self] in
                            self?.continuation?.yield(partial)
                        }
                    }
                }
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
        self.engine = engine
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw ComposerDictationError("The microphone could not record:", error)
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            dispatchOnMainActor { [weak self] in
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                onCaptureInterrupted(nil)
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
        if audioSessionActive {
            audioSessionActive = false
            audioSession.deactivate()
        }
    }

    func finalize() async throws {
        stopCapture()
        guard let worker else {
            continuation?.finish()
            return
        }
        self.worker = nil
        let transcript = try await withTaskCancellationHandler {
            try await worker.finalize()
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        if !transcript.isEmpty {
            continuation?.yield(ComposerDictationFragment(text: transcript, isFinal: true))
        }
        continuation?.finish()
        continuation = nil
    }

    func cancel() async {
        stopCapture()
        worker?.cancel()
        worker = nil
        continuation?.finish()
        continuation = nil
    }
}

/// Native operations run on one serial queue. Queued samples borrow the worker
/// weakly so cancelling can drop pending audio rather than draining the queue.
nonisolated final class TinyASRWorker: @unchecked Sendable {
    private static let sampleRate = 16_000
    private static let leadPadSamples = sampleRate * 200 / 1_000
    private static let trailPadSamples = sampleRate * 300 / 1_000
    private static let maxFullPassSamples = sampleRate * 300
    private static let shortClipRMSThreshold: Float = 0.005
    private static let finalBeam: UInt32 = 8

    private let queue = DispatchQueue(label: "dev.jaz.tinyasr", qos: .userInitiated)
    private let cancelled = Atomic(false)
    private var models: OpaquePointer?
    private var session: OpaquePointer?
    private let lang: String
    private let phrasesNL: String
    private var committedWords: [String] = []
    private var retainedPCM: [Float] = []
    private var overflowed = false

    init(lang: String) {
        self.lang = lang
        self.phrasesNL = TinyASRCatalog.techVocabulary.joined(separator: "\n")
    }

    convenience init(modelURL: URL, vadURL: URL, lang: String) throws {
        self.init(lang: lang)
        var err = [CChar](repeating: 0, count: 512)
        guard let loaded = modelURL.path.withCString({ mPath in
            vadURL.path.withCString { vPath in
                tinyasr_load_file(mPath, vPath, &err, err.count)
            }
        }) else {
            throw ComposerDictationError("Download this language again in Transcription settings.")
        }
        tinyasr_set_threads(loaded, 4)
        self.models = loaded
        guard let sess = lang.withCString({ lPtr in
            tinyasr_session_new(loaded, lPtr, nil, Self.finalBeam, 0, &err, err.count)
        }) else {
            throw ComposerDictationError("Try another language in Transcription settings.")
        }
        phrasesNL.withCString { pPtr in
            tinyasr_session_set_context_phrases(sess, pPtr, TinyASRCatalog.contextScore)
        }
        self.session = sess
    }

    deinit {
        tearDown()
    }

    // Called with exclusive ownership, either inside finalize's queue block or
    // on last release (which may itself happen on the queue). Never dispatch here.
    private func tearDown() {
        if let session { tinyasr_session_free(session) }
        session = nil
        if let models { tinyasr_free(models) }
        models = nil
        retainedPCM.removeAll(keepingCapacity: false)
    }

    func cancel() {
        // Never free handles under an in-flight native call. Skip pending work.
        cancelled.store(true, ordering: .relaxed)
    }

    func enqueue(_ samples: [Float], onPartial: @escaping @Sendable (ComposerDictationFragment) -> Void) {
        queue.async { [weak self] in
            guard let self, !cancelled.load(ordering: .relaxed), let session else { return }
            if !overflowed {
                if retainedPCM.count + samples.count <= Self.maxFullPassSamples {
                    retainedPCM.append(contentsOf: samples)
                } else {
                    overflowed = true
                    retainedPCM.removeAll(keepingCapacity: false)
                }
            }
            guard let jsonPtr = samples.withUnsafeBufferPointer({ buf in
                tinyasr_session_push(session, buf.baseAddress, buf.count)
            }) else { return }
            if let partial = Self.applySessionEvents(json: String(cString: jsonPtr), committed: &committedWords) {
                onPartial(partial)
            }
        }
    }

    @concurrent
    func finalize() async throws -> String {
        try queue.sync {
            defer { tearDown() }
            guard !cancelled.load(ordering: .relaxed) else { throw CancellationError() }
            try Task.checkCancellation()
            guard let session else { return "" }
            if let jsonPtr = tinyasr_session_finish(session) {
                _ = Self.applySessionEvents(json: String(cString: jsonPtr), committed: &committedWords)
            }
            if !overflowed, !retainedPCM.isEmpty, let models {
                try Task.checkCancellation()
                let full = try Self.transcribeFull(models: models, lang: lang, samples: retainedPCM, phrasesNL: phrasesNL)
                if !full.isEmpty {
                    return TinyASRCatalog.canonicalize(full)
                }
            }
            return TinyASRCatalog.canonicalize(committedWords.joined(separator: " ").trimmed)
        }
    }

    static func transcribeFile(modelURL: URL, vadURL: URL, lang: String, samples: [Float]) throws -> String {
        var err = [CChar](repeating: 0, count: 512)
        guard let loaded = modelURL.path.withCString({ mPath in
            vadURL.path.withCString { vPath in
                tinyasr_load_file(mPath, vPath, &err, err.count)
            }
        }) else {
            throw ComposerDictationError("Download this language again in Transcription settings.")
        }
        defer { tinyasr_free(loaded) }
        tinyasr_set_threads(loaded, 4)
        let phrasesNL = TinyASRCatalog.techVocabulary.joined(separator: "\n")
        return TinyASRCatalog.canonicalize(try transcribeFull(models: loaded, lang: lang, samples: samples, phrasesNL: phrasesNL))
    }

    static func padAudio(_ samples: [Float]) -> [Float] {
        var padded = [Float](repeating: 0, count: leadPadSamples + samples.count + trailPadSamples)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                padded.withUnsafeMutableBufferPointer { dst in
                    if let dstBase = dst.baseAddress {
                        dstBase.advanced(by: leadPadSamples).update(from: base, count: src.count)
                    }
                }
            }
        }
        return padded
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sum / Float(samples.count)).squareRoot()
    }

    private static func transcribeFull(models: OpaquePointer, lang: String, samples: [Float], phrasesNL: String) throws -> String {
        guard !samples.isEmpty else { return "" }
        let padded = padAudio(samples)
        var err = [CChar](repeating: 0, count: 512)
        guard let file = lang.withCString({ lPtr in
            tinyasr_file_new(models, lPtr, Self.finalBeam, &err, err.count)
        }) else {
            throw ComposerDictationError("Transcription failed. Try again.")
        }
        defer { tinyasr_file_free(file) }
        phrasesNL.withCString { pPtr in
            tinyasr_file_set_context_phrases(file, pPtr, TinyASRCatalog.contextScore)
        }
        padded.withUnsafeBufferPointer { buf in
            tinyasr_file_push(file, buf.baseAddress, buf.count)
        }
        tinyasr_file_finish(file)
        var words: [String] = []
        while let outPtr = tinyasr_file_next(file) {
            try Task.checkCancellation()
            words.append(contentsOf: parseWordsJSON(String(cString: outPtr)))
        }
        if words.isEmpty && rms(samples) >= shortClipRMSThreshold {
            try Task.checkCancellation()
            let rawPtr = lang.withCString { lPtr in
                phrasesNL.withCString { pPtr in
                    padded.withUnsafeBufferPointer { buf in
                        tinyasr_transcribe_raw(models, lPtr, buf.baseAddress, buf.count, Self.finalBeam, pPtr, TinyASRCatalog.contextScore, &err, err.count)
                    }
                }
            }
            if let rawPtr {
                defer { tinyasr_string_free(rawPtr) }
                words = parseWordsJSON(String(cString: rawPtr))
            }
        }
        return joinWords(words).trimmed
    }

    private struct WordDTO: Decodable {
        let text: String
        let join: Bool?
    }

    private struct EventDTO: Decodable {
        let type: String
        let words: [WordDTO]?
        let open: [WordDTO]?
        let tail: [WordDTO]?
    }

    private static func parseWordsJSON(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let dtos = try? JSONDecoder().decode([WordDTO].self, from: data)
        else { return [] }
        return flattenWords(dtos)
    }

    static func applySessionEvents(json: String, committed: inout [String]) -> ComposerDictationFragment? {
        guard let data = json.data(using: .utf8),
              let events = try? JSONDecoder().decode([EventDTO].self, from: data)
        else { return nil }
        // nil means no update. An explicit empty list withdraws the previous guess.
        var tentative: [String]?
        for event in events {
            switch event.type {
            case "commit":
                let words = flattenWords(event.words ?? [])
                if !words.isEmpty {
                    committed.append(contentsOf: words)
                    tentative = []
                }
            case "replace":
                committed = flattenWords(event.words ?? [])
                tentative = []
            case "partial":
                tentative = flattenWords(event.open ?? []) + flattenWords(event.tail ?? [])
            default:
                break
            }
        }
        guard let words = tentative else { return nil }
        let text = TinyASRCatalog.canonicalize(joinWords(committed + words))
        // A streaming commit is still a preview until the full pass completes.
        let ending = TinyASRCatalog.canonicalize(joinWords(words))
        return ComposerDictationFragment(text: text, isFinal: false, liveEnding: ending)
    }

    private static func flattenWords(_ dtos: [WordDTO]) -> [String] {
        var out: [String] = []
        for dto in dtos where !dto.text.isEmpty {
            if dto.join == true, let last = out.indices.last {
                out[last] += dto.text
            } else {
                out.append(dto.text)
            }
        }
        return out
    }

    private static func joinWords(_ words: [String]) -> String {
        words.joined(separator: " ")
    }
}

/// Runs synchronously on MainActor when already on the main thread, otherwise hops safely.
private nonisolated func dispatchOnMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(work)
    } else {
        Task { @MainActor in
            work()
        }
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
