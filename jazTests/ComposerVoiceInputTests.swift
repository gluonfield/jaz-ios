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
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: false, voiceAvailable: false), .none)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: true, voiceAvailable: false), .send)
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

    func testSavedBotSpeechAppearsInBothHistoriesWithSpokenTimestamps() throws {
        let snapshot = try JSONDecoder().decode(LiveVoiceSnapshot.self, from: Data("""
        {
          "session":{"id":"bot-1","slug":"prime","title":"Prime","status":"idle","runtime":"acp","source_type":"bot",
                     "created_at":"2026-11-09T08:00:00Z","updated_at":"2026-11-09T09:00:10Z"},
          "messages":[
            {"seq":1,"role":"user","content":"Morning","created_at":"2026-11-09T09:00:00Z"},
            {"seq":2,"role":"user","content":"Delegation receipt","created_at":"2026-11-09T09:00:04Z",
             "blocks":[{"type":"voice_context","id":"call-1","request_id":"request-1"}]},
            {"seq":3,"role":"user","content":"Fallback receipt","created_at":"2026-11-09T09:00:05Z",
             "blocks":[{"type":"voice_context","id":"call-2","request_id":"request-2"}]},
            {"seq":4,"role":"assistant","content":"Private scratchpad","created_at":"2026-11-09T09:00:06Z"}
          ],
          "events":[
            {"seq":5,"session_id":"bot-1","type":"voice_message","at":"2026-11-09T09:00:08Z",
             "voice":{"id":"reply","call_id":"call-1","role":"assistant","text":"Checking","at":"2026-11-09T09:00:03Z"},
             "projection_key":"voice:bot-1:call-1:reply","projection_op":"replace"},
            {"seq":6,"session_id":"bot-1","type":"voice_message","at":"2026-11-09T09:00:09Z",
             "voice":{"id":"question","call_id":"call-1","role":"user","text":"Any updates?","at":"2026-11-09T09:00:02Z"},
             "projection_key":"voice:bot-1:call-1:question","projection_op":"replace"}
          ]
        }
        """.utf8))
        let history = try XCTUnwrap(snapshot.history)
        let messages = history.messages
        let original = history.events
        var final = try XCTUnwrap(original.first)
        final.seq = 7
        final.voice?.text = "The schedule is clear."
        let events = SessionEventLogic.merge(original, with: final)

        let timeline = BotChatBuilder.build(messages: messages, events: events).entries
        XCTAssertEqual(timeline.map(\.id), ["message:1", "voice:call-1:question", "voice:call-1:reply", "message:3"])
        XCTAssertEqual(timeline.map(\.isFromUser), [true, true, false, true])
        XCTAssertEqual(timeline.first { $0.id == "voice:call-1:reply" }?.content,
                       .bot(botID: "bot-1", name: "", text: "The schedule is clear."))

        let callHistory = LiveVoiceChatLine.botHistory(messages: messages, events: events)
        XCTAssertEqual(callHistory.map(\.id), timeline.map(\.id))
        XCTAssertEqual(callHistory.map(\.text), ["Morning", "Any updates?", "The schedule is clear.", "Fallback receipt"])
    }

    func testDuplicateVoiceEventsWithoutProjectionKeyDeduplicateInMergeAndBotChat() throws {
        let first = SessionEvent(
            seq: 10,
            sessionID: "prime",
            type: "voice_message",
            content: nil,
            acp: nil,
            plan: nil,
            permission: nil,
            presentation: nil,
            at: "2026-11-30T17:01:00Z",
            voice: LiveVoiceMessage(
                id: "reply-1",
                callID: "call-1",
                role: "assistant",
                text: "Hey—doing well.",
                at: "2026-11-30T17:01:00Z"
            )
        )
        let updated = SessionEvent(
            seq: 11,
            sessionID: "prime",
            type: "voice_message",
            content: nil,
            acp: nil,
            plan: nil,
            permission: nil,
            presentation: nil,
            at: "2026-11-30T17:01:01Z",
            voice: LiveVoiceMessage(
                id: "reply-1",
                callID: "call-1",
                role: "assistant",
                text: "Hey—doing well. What's on your mind?",
                at: "2026-11-30T17:01:00Z"
            )
        )

        let merged = SessionEventLogic.merge([first], with: updated)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].voice?.text, "Hey—doing well. What's on your mind?")

        // Even if raw unmerged duplicates reach BotChatBuilder directly, only one entry renders.
        let built = BotChatBuilder.build(messages: [], events: [first, updated], botName: "Prime")
        XCTAssertEqual(built.entries.count, 1)
        XCTAssertEqual(
            built.entries[0].content,
            .bot(botID: "prime", name: "Prime", text: "Hey—doing well. What's on your mind?")
        )
    }

    func testDictationAudioSessionRetriesMixableOnCannotInterruptOthers() throws {
        var configurations: [DictationAudioSession.Configuration] = []
        var activeCalls: [Bool] = []
        var activations = 0
        let audioSession = DictationAudioSession(
            setCategory: { category, mode, options in
                configurations.append(.init(category: category, mode: mode, options: options))
            },
            setActive: { active, _ in
                activeCalls.append(active)
                if active {
                    activations += 1
                    if activations == 1 {
                        throw NSError(
                            domain: NSOSStatusErrorDomain,
                            code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: "Session activation failed"]
                        )
                    }
                }
            }
        )

        try audioSession.activate()

        XCTAssertEqual(configurations, [DictationAudioSession.primary, DictationAudioSession.mixable])
        XCTAssertEqual(activeCalls, [true, false, true])
    }

    func testDictationAudioSessionPropagatesNonMixableErrorWithoutRetry() {
        var activations = 0
        let audioSession = DictationAudioSession(
            setCategory: { _, _, _ in },
            setActive: { active, _ in
                if active {
                    activations += 1
                    throw NSError(
                        domain: NSOSStatusErrorDomain,
                        code: AVAudioSession.ErrorCode.cannotStartPlaying.rawValue,
                        userInfo: [NSLocalizedDescriptionKey: "Session activation failed"]
                    )
                }
            }
        )

        XCTAssertThrowsError(try audioSession.activate())
        XCTAssertEqual(activations, 1)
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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "", session: transportSession)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}"#.utf8))
            }
            if request.url?.path == "/v1/voice/connect" {
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (200, Data(#"{"session":{"id":"v","title":"V","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            }
            return (204, Data())
        }
        let peer = StubVoicePeerTransport()
        let voice = LiveVoiceSession(
            client: client,
            sessionID: UUID().uuidString,
            idleTimerGuard: guardRef,
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer {
            dictation.cancel()
            voice.dispose()
            StubBackendURLProtocol.handler = nil
        }

        dictation.start { _ in }
        try await waitUntil { dictation.phase == .recording }
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        voice.start()
        try await waitUntil { voice.phase == .listening }
        XCTAssertEqual(guardRef.activeCount, 2)
        XCTAssertTrue(guardRef.isIdleTimerDisabled)

        dictation.cancel()
        XCTAssertEqual(guardRef.activeCount, 1)
        XCTAssertTrue(guardRef.isIdleTimerDisabled, "Ending dictation must not re-enable auto-lock while live voice is active")

        voice.end()
        try await waitUntil { voice.phase == .off }
        XCTAssertEqual(guardRef.activeCount, 0)
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        XCTAssertEqual(transitions, [true, false])
    }

    func testLiveVoiceSessionReleasesIdleTimerOnFailDisposeAndDeinit() async throws {
        var transitions: [Bool] = []
        let guardRef = IdleTimerGuard { transitions.append($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "", session: transportSession)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}"#.utf8))
            }
            if request.url?.path == "/v1/voice/connect" {
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (200, Data(#"{"session":{"id":"v","title":"V","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            }
            return (204, Data())
        }
        defer {
            StubBackendURLProtocol.handler = nil
        }

        let sessionA = LiveVoiceSession(
            client: client,
            sessionID: UUID().uuidString,
            idleTimerGuard: guardRef,
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true }
        )
        sessionA.start()
        XCTAssertTrue(guardRef.isIdleTimerDisabled)
        try await waitUntil { sessionA.phase == .listening }
        XCTAssertEqual(guardRef.activeCount, 1)
        sessionA.fail("Disconnected")
        XCTAssertFalse(guardRef.isIdleTimerDisabled)
        sessionA.dispose()

        var sessionB: LiveVoiceSession? = LiveVoiceSession(
            client: client,
            sessionID: UUID().uuidString,
            idleTimerGuard: guardRef,
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true }
        )
        sessionB?.start()
        try await waitUntil { sessionB?.phase == .listening }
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

    func testWaveformMovesBetweenSamplesAndAcrossBarBoundaries() throws {
        var signal = DictationWaveform()
        signal.record(0, at: 0)
        signal.record(0.2, at: 0.05)
        let step = DictationWaveform.interval
        let pitch = DictationWaveform.pitch
        // Follow one bar as the next bar enters from the right.
        func bar(at time: Double, index: Int) throws -> (x: Double, height: Double) {
            var bars: [(Double, Double)] = []
            signal.bars(at: time, width: 120) { x, height, opacity in
                XCTAssertTrue((0...1).contains(opacity))
                XCTAssertTrue((3...26).contains(height))
                bars.append((x, height))
            }
            return try XCTUnwrap(bars.dropFirst(index).first)
        }
        let first = try bar(at: 5.25 * step, index: 3)
        let next = try bar(at: 5.5 * step, index: 3)
        let crossed = try bar(at: 6.25 * step, index: 4)
        XCTAssertEqual(first.x - next.x, pitch / 4, accuracy: 0.001)
        XCTAssertEqual(first.x - crossed.x, pitch, accuracy: 0.001)
        XCTAssertEqual(first.height, crossed.height, accuracy: 0.001)
        XCTAssertGreaterThan(first.height, 3)
        XCTAssertLessThan(first.height, 26)
    }

    func testPreviewPreservesSpacingAndIgnoresOutdatedEndings() {
        let preview = DictationPreview(text: "  Send to 李明。  ", ending: "李明。")
        XCTAssertEqual(preview.prefix, "Send to ")
        XCTAssertEqual(preview.prefix + preview.ending, preview.text)
        let change = DictationPreview(text: "Send this to Sam", ending: "this to Sam", previous: "Send this to Jane")
        XCTAssertEqual(change.prefix, "Send this to ")
        XCTAssertEqual(change.ending, "Sam")
        let corrected = DictationPreview(text: "Send to Sam", ending: "Samuel")
        XCTAssertEqual(corrected.prefix, corrected.text)
        XCTAssertEqual(corrected.ending, "")
    }

    func testDictationStreamsLivePartialsAndClosesSilentlyWhenEmpty() async throws {
        let guardRef = IdleTimerGuard { _ in }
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
        try await waitUntil { dictation.phase == .recording }

        createdEngines[0].emit("Testing live", isFinal: false)
        try await waitUntil { dictation.preview.text == "Testing live" }

        createdEngines[0].emit("Testing live transcript.", isFinal: true)
        dictation.finish()
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(dictation.preview, DictationPreview())
        XCTAssertNil(dictation.error)
        XCTAssertEqual(delivered, ["Testing live transcript."])

        // Start and stop immediately with no speech: close cleanly with no error.
        delivered.removeAll()
        dictation.start { delivered.append($0) }
        try await waitUntil { dictation.phase == .recording }
        dictation.finish()
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(dictation.preview, DictationPreview())
        XCTAssertNil(dictation.error)
        XCTAssertTrue(delivered.isEmpty)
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

    func testDictationSendRequiresExplicitRequestAndCleanCompletion() async throws {
        for requestSend in [false, true] {
            let engine = StubDictationEngine()
            let dictation = ComposerDictation(
                idleTimerGuard: IdleTimerGuard { _ in },
                notificationCenter: NotificationCenter(),
                backgroundTaskHandler: makeStubBackgroundTasks().handler,
                makeEngine: { engine }
            )
            var decisions: [Bool] = []
            dictation.startWithDisposition { _, disposition in decisions.append(disposition == .send) }
            try await waitUntil { dictation.phase == .recording }
            engine.emit("Hello", isFinal: true)
            if requestSend { dictation.finishAndSend() } else { dictation.finish() }
            try await waitUntil { dictation.phase == nil }
            XCTAssertEqual(decisions, [requestSend])
            XCTAssertFalse(dictation.sendRequested)
        }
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
        dictation.startWithDisposition { text, disposition in
            XCTAssertEqual(disposition, .recoveredDraft)
            delivered = text
        }
        try await waitUntil { dictation.phase == .recording }

        engine.emit("First sentence.", isFinal: true)
        engine.emit("second half still speaking", isFinal: false)
        try await Task.sleep(for: .milliseconds(20))

        dictation.finishAndSend()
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

    func testEmptyFinalPassNeverSendsTheLiveGuess() async throws {
        let engine = StubDictationEngine()
        let dictation = ComposerDictation(
            idleTimerGuard: IdleTimerGuard { _ in },
            backgroundTaskHandler: makeStubBackgroundTasks().handler,
            makeEngine: { engine }
        )
        var disposition: ComposerDictation.Disposition?
        dictation.startWithDisposition { _, result in disposition = result }
        try await waitUntil { dictation.phase == .recording }
        engine.emit("unfinished", isFinal: false)
        try await waitUntil { !dictation.preview.text.isEmpty }
        dictation.finishAndSend()
        try await waitUntil { dictation.phase == nil }
        XCTAssertEqual(disposition, .recoveredDraft)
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
        var disposition: ComposerDictation.Disposition?
        dictation.startWithDisposition { delivered = $0; disposition = $1 }
        try await waitUntil { dictation.phase == .recording }
        engine.emit("Saved right before suspension", isFinal: false)
        try await waitUntil { !dictation.preview.text.isEmpty }

        dictation.finishAndSend()
        XCTAssertEqual(events, ["beginBackgroundTask", "stopCapture"])
        XCTAssertEqual(dictation.phase, .transcribing)

        try await waitUntil { engine.finalizeCalls == 1 }
        bg.state.expire()
        try await waitUntil { dictation.phase == nil }

        XCTAssertEqual(delivered, "Saved right before suspension")
        XCTAssertEqual(disposition, .recoveredDraft)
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
