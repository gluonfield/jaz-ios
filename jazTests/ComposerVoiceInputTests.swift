@preconcurrency import AVFoundation
import UIKit
import XCTest
@testable import jaz

@MainActor
final class ComposerVoiceInputTests: XCTestCase {
    func testPrimaryActionBecomesVoiceOnlyForAnEmptyIdleDraft() {
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: false, voiceAvailable: true), .voice)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: true, voiceAvailable: true), .send)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: true, hasContent: false, voiceAvailable: true), .stop)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: true, hasContent: true, voiceAvailable: true), .send)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: false, voiceAvailable: false), .send)
    }

    func testDictatedTextJoinsTheDraftWithNaturalSpacing() {
        for (draft, transcript, expected) in [
            ("", " Hello there ", "Hello there"),
            ("Hello", "there", "Hello there"),
            ("Hello ", "there", "Hello there"),
            ("(", "note", "(note"),
            ("Hello", ", there", "Hello, there"),
            ("Hello", "   ", "Hello"),
        ] {
            XCTAssertEqual(ComposerDictation.inserting(transcript, into: draft), expected)
        }
    }

    func testVoiceChatShowsThreadTurnsWithoutEmptyOrSystemMessages() {
        let lines = LiveVoiceChatLine.threadHistory(
            messages: [
                ChatMessage(seq: 1, role: "system", content: "Hidden", blocks: [], createdAt: "2026-11-09T09:00:00Z"),
                ChatMessage(seq: 2, role: "user", content: "Status?", blocks: [], createdAt: "2026-11-09T09:00:01Z"),
                ChatMessage(seq: 3, role: "assistant", content: "  ", blocks: [], createdAt: "2026-11-09T09:00:02Z"),
                ChatMessage(seq: 4, role: "assistant", content: "On track.", blocks: [], createdAt: "2026-11-09T09:00:03Z"),
            ]
        )
        XCTAssertEqual(lines.map(\.text), ["Status?", "On track."])
        XCTAssertEqual(lines.map(\.isUser), [true, false])
    }

    func testVoiceChatKeepsABotsPrivateTextOutOfTheLog() {
        let lines = LiveVoiceChatLine.botHistory(
            messages: [
                ChatMessage(seq: 1, role: "user", content: "Morning", blocks: [], createdAt: "2026-11-09T09:00:00Z"),
                ChatMessage(seq: 2, role: "assistant", content: "Private scratchpad", blocks: [], createdAt: "2026-11-09T09:00:05Z"),
            ],
            events: []
        )
        XCTAssertFalse(lines.contains { $0.text == "Private scratchpad" })
    }

    // MARK: - IdleTimerGuard

    func testIdleTimerGuardReferenceCountsAndPreventsDoubleReleaseUnderflow() {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }

        let leaseA = guardRef.acquire()
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertEqual(transitions, [true])

        let leaseB = guardRef.acquire()
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(guardRef.activeCount, 2)
        XCTAssertEqual(transitions, [true])

        leaseA.invalidate()
        leaseA.invalidate()
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertEqual(transitions, [true])

        leaseB.invalidate()
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertEqual(transitions, [true, false])
    }

    func testIdleTimerGuardReleasesOnDeinitAndSupportsReentrancy() {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }

        do {
            let lease = guardRef.acquire()
            XCTAssertTrue(guardRef.isIdleTimerDisabled)
            _ = lease
        }
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertEqual(transitions, [true, false])

        let second = guardRef.acquire()
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        second.invalidate()
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(transitions, [true, false, true, false])
    }

    func testSharedIdleTimerGuardCoordinatesDictationAndLiveVoice() async throws {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }
        let engine = StubDictationEngine()
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )
        let client = APIClient(baseURL: "https://voice.invalid", token: "")
        let voice = LiveVoiceSession(client: client, sessionID: UUID().uuidString, idleTimerGuard: guardRef)
        defer {
            dictation.cancel()
            voice.dispose()
        }

        dictation.start { _ in }
        try await waitUntil { dictation.phase == .recording }
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        voice.receive(["type": "state", "value": ["phase": "listening"]])
        XCTAssertEqual(guardRef.activeCount, 2)
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        dictation.cancel()
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertTrue(guardRef.isIdleTimerDisabled, "Ending dictation must not re-enable auto-lock while live voice is active")

        voice.end()
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(transitions, [true, false])
    }

    func testLiveVoiceSessionReleasesIdleTimerOnFailDisposeAndDeinit() {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }
        let client = APIClient(baseURL: "https://voice.invalid", token: "")

        let sessionA = LiveVoiceSession(client: client, sessionID: UUID().uuidString, idleTimerGuard: guardRef)
        sessionA.receive(["type": "state", "value": ["phase": "connecting"]])
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        sessionA.receive(["type": "state", "value": ["phase": "listening"]])
        XCTAssertEqual(guardRef.activeCount, 1)
        sessionA.fail("Disconnected")
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        sessionA.dispose()

        var sessionB: LiveVoiceSession? = LiveVoiceSession(client: client, sessionID: UUID().uuidString, idleTimerGuard: guardRef)
        sessionB?.receive(["type": "state", "value": ["phase": "listening"]])
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        sessionB = nil
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(transitions, [true, false, true, false])
    }

    // MARK: - ComposerDictation wake-lock lifecycle

    func testDictationAcquiresReleasesAndSupportsReentrancy() async throws {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }
        var createdEngines: [StubDictationEngine] = []
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: {
                let engine = StubDictationEngine()
                createdEngines.append(engine)
                return engine
            }
        )

        var delivered: [String] = []
        dictation.start { delivered.append($0) }
        // Re-entrant start while already active must be ignored.
        dictation.start { delivered.append($0) }
        try await waitUntil { dictation.phase == .recording }
        XCTAssertEqual(createdEngines.count, 1)
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        createdEngines[0].emit("First message", isFinal: true)
        dictation.finish()
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(delivered, ["First message"])
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)

        // Subsequent start after completion acquires and releases cleanly again.
        dictation.start { delivered.append($0) }
        try await waitUntil { dictation.phase == .recording }
        XCTAssertEqual(createdEngines.count, 2)
        XCTAssertEqual(guardRef.activeCount, 1)

        createdEngines[1].emit("Second message", isFinal: true)
        dictation.finish()
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(delivered, ["First message", "Second message"])
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertEqual(transitions, [true, false, true, false])
    }

    func testDictationReleasesIdleTimerOnErrorAndCancel() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let failingEngine = StubDictationEngine()
        failingEngine.prepareError = StubError("Microphone permission denied")
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { failingEngine }
        )

        dictation.start { _ in XCTFail("Should not complete on prepare error") }
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(dictation.error, "Microphone permission denied")
        XCTAssertFalse(guardRef.isIdleTimerDisabled)

        let cancelEngine = StubDictationEngine()
        let cancellable = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { cancelEngine }
        )
        var completed = false
        cancellable.start { _ in completed = true }
        try await waitUntil { cancellable.phase == .recording }
        cancelEngine.emit("Should be discarded", isFinal: true)
        cancellable.cancel()
        XCTAssertNil(cancellable.phase)
        XCTAssertNil(cancellable.error)
        XCTAssertFalse(completed)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(cancelEngine.stopCaptureCalls, 1)
    }

    func testDictationReleasesIdleTimerAndStopsCaptureOnDeinit() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let engine = StubDictationEngine()
        var dictation: ComposerDictation? = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )

        dictation?.start { _ in }
        try await waitUntil { dictation?.phase == .recording }
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        dictation = nil
        XCTAssertFalse(guardRef.isIdleTimerDisabled, "Dropping ComposerDictation must release the idle-timer lease")
        XCTAssertGreaterThanOrEqual(engine.stopCaptureCalls, 1)
    }

    // MARK: - Audio interruption & background preservation

    func testAudioSessionInterruptionFinalizesAndPreservesTranscript() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let center = NotificationCenter()
        let engine = StubDictationEngine()
        let bg = makeStubBackgroundTasks()
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: center,
            backgroundTaskHandler: bg.handler,
            makeEngine: { engine }
        )

        var delivered: String?
        dictation.start { delivered = $0 }
        try await waitUntil { dictation.phase == .recording }

        engine.emit("Check the deployment logs", isFinal: true)
        engine.onFinalize = { engine in
            engine.emit(" before merging", isFinal: true)
            engine.finishStream()
        }

        // Ignore `.ended` while recording.
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
        )
        XCTAssertEqual(dictation.phase, .recording)

        // `.began` triggers finalization rather than cancellation.
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(delivered, "Check the deployment logs before merging")
        XCTAssertNil(dictation.error)
        XCTAssertEqual(engine.finalizeCalls, 1)
        XCTAssertEqual(engine.cancelCalls, 0)
        XCTAssertEqual(bg.state.endedCount, 1)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
    }

    func testBackgroundFinishAfterInterruptionDoesNotCancelInFlightFinalization() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let center = NotificationCenter()
        let engine = StubDictationEngine()
        engine.autoFinishOnFinalize = false
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: center,
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )

        var delivered: String?
        dictation.start { delivered = $0 }
        try await waitUntil { dictation.phase == .recording }
        engine.emit("Long voice memo", isFinal: true)

        // Interruption begins finalization.
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        XCTAssertEqual(dictation.phase, .transcribing)

        // SwiftUI scenePhase == .background calls finish() again while transcribing.
        dictation.finish()
        XCTAssertEqual(dictation.phase, .transcribing, "Second finish() while transcribing must be a no-op, not cancel")
        XCTAssertEqual(engine.cancelCalls, 0)

        engine.emit(" preserved across lock", isFinal: true)
        engine.finishStream()
        try await waitUntil { dictation.phase == nil }

        XCTAssertEqual(delivered, "Long voice memo preserved across lock")
        XCTAssertNil(dictation.error)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
    }

    func testFinalizationFailurePreservesFinalizedAndVolatileTranscript() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let engine = StubDictationEngine()
        engine.finalizeError = StubError("Speech service interrupted")
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )

        var delivered: String?
        dictation.start { delivered = $0 }
        try await waitUntil { dictation.phase == .recording }

        engine.emit("First sentence.", isFinal: true)
        engine.emit("second half still speaking", isFinal: false)
        try await Task.sleep(for: .milliseconds(20))

        dictation.finish()
        try await waitUntil { dictation.phase == nil }

        XCTAssertEqual(delivered, "First sentence. second half still speaking")
        XCTAssertNil(dictation.error, "Preserved transcript should deliver cleanly without an error alert")
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
    }

    func testCaptureInterruptionPreservesRecordedSpeech() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let engine = StubDictationEngine()
        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )

        var delivered: String?
        dictation.start { delivered = $0 }
        try await waitUntil { dictation.phase == .recording }

        engine.emit("Spoken before AirPods disconnected", isFinal: true)
        try await Task.sleep(for: .milliseconds(20))

        engine.triggerCaptureInterruption(nil)
        try await waitUntil { dictation.phase == nil }

        XCTAssertEqual(delivered, "Spoken before AirPods disconnected")
        XCTAssertNil(dictation.error)
        XCTAssertEqual(engine.finalizeCalls, 1)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
    }

    func testBackgroundTaskStartsBeforeStopCaptureAndSalvagesOnExpiration() async throws {
        let guardRef = IdleTimerGuard { _ in }
        let engine = StubDictationEngine()
        engine.autoFinishOnFinalize = false
        let bg = makeStubBackgroundTasks()
        var events: [String] = []
        bg.state.onBegin = { events.append("beginBackgroundTask") }
        engine.onStopCapture = { events.append("stopCapture") }

        let dictation = ComposerDictation(
            idleTimerGuard: guardRef,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: bg.handler,
            makeEngine: { engine }
        )

        var delivered: String?
        dictation.start { delivered = $0 }
        try await waitUntil { dictation.phase == .recording }
        engine.emit("Saved right before suspension", isFinal: false)
        try await Task.sleep(for: .milliseconds(20))

        dictation.finish()
        XCTAssertEqual(events, ["beginBackgroundTask", "stopCapture"])
        XCTAssertEqual(dictation.phase, .transcribing)

        bg.state.expire()
        try await waitUntil { dictation.phase == nil }

        XCTAssertEqual(delivered, "Saved right before suspension")
        XCTAssertNil(dictation.error)
        XCTAssertEqual(bg.state.endedCount, 1)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
    }

    // MARK: - Helpers

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeStubBackgroundTasks() -> (handler: ComposerDictationBackgroundTaskHandler, state: StubBackgroundTaskState) {
        let state = StubBackgroundTaskState()
        let handler = ComposerDictationBackgroundTaskHandler(
            begin: { _, expiration in
                state.beginCount += 1
                state.onBegin?()
                state.expiration = expiration
                return UIBackgroundTaskIdentifier(rawValue: state.beginCount)
            },
            end: { _ in
                state.endedCount += 1
                state.expiration = nil
            }
        )
        return (handler, state)
    }
}

private struct StubError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

@MainActor
private final class StubBackgroundTaskState {
    var beginCount = 0
    var endedCount = 0
    var onBegin: (@MainActor () -> Void)?
    var expiration: (@MainActor () -> Void)?

    func expire() {
        let handler = expiration
        expiration = nil
        handler?()
    }
}

@MainActor
private final class StubDictationEngine: ComposerDictationEngine {
    var prepareError: Error?
    var startCaptureError: Error?
    var finalizeError: Error?
    var autoFinishOnFinalize = true
    var onStopCapture: (@MainActor () -> Void)?
    var onFinalize: (@MainActor (StubDictationEngine) -> Void)?

    private(set) var stopCaptureCalls = 0
    private(set) var finalizeCalls = 0
    private(set) var cancelCalls = 0

    private var continuation: AsyncThrowingStream<ComposerDictationFragment, Error>.Continuation?
    private var captureInterruptedHandler: (@MainActor (Error?) -> Void)?

    func prepare(
        onPhaseChange: @escaping @MainActor (ComposerDictation.Phase) -> Void
    ) async throws -> AsyncThrowingStream<ComposerDictationFragment, Error> {
        if let prepareError {
            throw prepareError
        }
        return AsyncThrowingStream { continuation in
            self.continuation = continuation
        }
    }

    func startCapture(
        onLevel: @escaping @MainActor (Double) -> Void,
        onCaptureInterrupted: @escaping @MainActor (Error?) -> Void
    ) async throws {
        if let startCaptureError {
            throw startCaptureError
        }
        captureInterruptedHandler = onCaptureInterrupted
    }

    func stopCapture() {
        stopCaptureCalls += 1
        onStopCapture?()
    }

    func finalize() async throws {
        finalizeCalls += 1
        if let finalizeError {
            throw finalizeError
        }
        if let onFinalize {
            onFinalize(self)
        } else if autoFinishOnFinalize {
            finishStream()
        }
    }

    func cancel() async {
        cancelCalls += 1
        finishStream()
    }

    func emit(_ text: String, isFinal: Bool) {
        continuation?.yield(ComposerDictationFragment(text: text, isFinal: isFinal))
    }

    func finishStream(throwing error: Error? = nil) {
        if let error {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        continuation = nil
    }

    func triggerCaptureInterruption(_ error: Error?) {
        captureInterruptedHandler?(error)
    }
}
