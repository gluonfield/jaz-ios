import AudioToolbox
import Foundation
import XCTest
@testable import jaz

@MainActor
final class LiveVoiceBargeInAndArbiterTests: XCTestCase {
    override func tearDown() async throws {
        StubBackendURLProtocol.handler = nil
        try await super.tearDown()
    }

    func testLineArbiterReleasesCallersOnDelegationSilenceAndAssistantTakeover() async throws {
        var delivered: [LiveVoiceArbiter.Item] = []
        let arbiter = LiveVoiceArbiter(
            settleDelay: .milliseconds(20),
            callerSilenceTimeout: .milliseconds(80)
        ) { item in
            delivered.append(item)
        }
        arbiter.providerReady()

        // 1) OpenAI FramelessBidi delegation arrives during an open user turn without turn.done.
        arbiter.userTurnStarted(turnID: "u1")
        XCTAssertEqual(arbiter.lineState, .callers)
        arbiter.userDelegated(turnID: "u1")
        XCTAssertEqual(arbiter.lineState, .free)
        arbiter.submit(.init(kind: .taskResult, key: "task:u1", text: "Prime reply", speak: true, delegationID: "item_1", sourceSeq: 5085))
        XCTAssertEqual(delivered.map(\.text), ["Prime reply"])
        delivered.removeAll()

        // 2) Open user turn with neither delegation nor turn.done stays .callers while speech continues,
        // then releases via callerSilenceTimeout and flushes queued taskResult.
        arbiter.userTurnStarted(turnID: "u2")
        XCTAssertEqual(arbiter.lineState, .callers)
        arbiter.submit(.init(kind: .taskResult, key: "task:u2", text: "Queued answer", speak: true, delegationID: "item_2", sourceSeq: 5086))
        XCTAssertTrue(delivered.isEmpty)
        try await Task.sleep(for: .milliseconds(45))
        arbiter.noteCallerSpeech()
        XCTAssertEqual(arbiter.lineState, .callers, "Ongoing speech must extend caller silence timeout")
        XCTAssertTrue(delivered.isEmpty)
        try await waitUntil { delivered.count == 1 }
        XCTAssertEqual(arbiter.lineState, .free)
        XCTAssertEqual(delivered.first?.text, "Queued answer")
        delivered.removeAll()

        // 3) Assistant taking the floor clears a dangling user turn even if turn.done(user) was omitted.
        arbiter.userTurnStarted(turnID: "u3")
        XCTAssertEqual(arbiter.lineState, .callers)
        arbiter.assistantTurnStarted(turnID: "a3")
        XCTAssertEqual(arbiter.lineState, .busy)
        arbiter.submit(.init(kind: .taskResult, key: "task:u3", text: "After assistant", speak: true, delegationID: "item_3", sourceSeq: 5087))
        arbiter.assistantTurnEnded(turnID: "a3")
        XCTAssertEqual(arbiter.lineState, .free)
        try await waitUntil { delivered.count == 1 }
        XCTAssertEqual(delivered.first?.text, "After assistant")
    }

    func testLineArbiterReleasesBusyOnAssistantSilenceTimeoutAndExtendsOnSpeech() async throws {
        var delivered: [LiveVoiceArbiter.Item] = []
        let arbiter = LiveVoiceArbiter(
            settleDelay: .milliseconds(20),
            callerSilenceTimeout: .milliseconds(80),
            assistantSilenceTimeout: .milliseconds(90)
        ) { item in
            delivered.append(item)
        }
        arbiter.providerReady()

        arbiter.assistantTurnStarted(turnID: "a-stuck")
        XCTAssertEqual(arbiter.lineState, .busy)
        arbiter.submit(.init(kind: .taskResult, key: "task:cloud-1", text: "Turn finished cleanly.", speak: true, delegationID: "del-1", sourceSeq: 91))
        XCTAssertTrue(delivered.isEmpty)

        try await Task.sleep(for: .milliseconds(45))
        arbiter.noteAssistantSpeech()
        XCTAssertEqual(arbiter.lineState, .busy, "Assistant transcript chunks must extend assistant silence timeout")
        XCTAssertTrue(delivered.isEmpty)

        try await waitUntil { delivered.count == 1 }
        XCTAssertEqual(arbiter.lineState, .free)
        XCTAssertEqual(delivered.first?.text, "Turn finished cleanly.")
        XCTAssertEqual(delivered.first?.delegationID, "del-1")
    }

    func testCloudRegularThreadDeliversCompletedReplyTailAfterSnapshotFlushesAssistantDelta() async throws {
        var emitted: [LiveVoiceArbiter.Item] = []
        var onEvent: (@MainActor (LiveVoiceContext.EventInfo) -> Void)?
        var snapshotIndex = 0
        let threadID = "3fd54d7e-62d0-490f-a248-5746a2e6c567"

        let snapshots = [
            // Initial idle snapshot
            """
            {"session":{"id":"\(threadID)","title":"Cloud Thread","status":"idle"},"messages":[],"events":[],"latest_event_seq":84}
            """,
            // Running snapshot after user spoke; voice_context links the task to seq 85
            """
            {"session":{"id":"\(threadID)","title":"Cloud Thread","status":"running"},
             "messages":[{"seq":85,"role":"user","content":"Fix the steer bug","created_at":"2026-12-06T12:34:00Z",
              "blocks":[{"type":"voice_context","id":"call-cloud","request_id":"req-1"}]}],
             "events":[],"latest_event_seq":85}
            """,
            // Completed Cloud snapshot: projectTranscriptWindow flushed assistant_delta into messages[] and omitted acp_message from events[]
            """
            {"session":{"id":"\(threadID)","title":"Cloud Thread","status":"idle"},
             "messages":[
              {"seq":85,"role":"user","content":"Fix the steer bug","created_at":"2026-12-06T12:34:00Z",
               "blocks":[{"type":"voice_context","id":"call-cloud","request_id":"req-1"}]},
              {"seq":88,"role":"assistant","content":"Checked staging. Fixed the steer bug.","created_at":"2026-12-06T12:34:05Z"}
             ],
             "events":[
              {"seq":89,"session_id":"\(threadID)","type":"acp","at":"2026-12-06T12:34:05Z","acp":{"id":"\(threadID)","state":"idle"}}
             ],
             "latest_event_seq":89}
            """
        ]

        let stream = LiveVoiceTaskStream(
            callID: "call-cloud",
            readSnapshot: { _ in
                let idx = min(snapshotIndex, snapshots.count - 1)
                snapshotIndex += 1
                return try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(snapshots[idx].utf8))
            },
            subscribeEvents: { _, eventHandler, _ in
                onEvent = eventHandler
                return {}
            },
            emitItem: { emitted.append($0) },
            onState: { _, _, _ in }
        )
        defer { stream.stop() }

        _ = try await stream.loadInitialContext().value
        stream.start()

        stream.follow(LiveVoiceTask(id: "req-1", callID: "call-cloud", delegationID: "del-cloud-1"))
        try await waitUntil { snapshotIndex == 2 }

        // SSE delivers partial assistant_delta projected as Cloud `acp` with `acp.assistant`.
        let rawDelta = try JSONDecoder().decode(
            LiveVoiceContext.EventInfo.self,
            from: Data("""
            {"seq":86,"session_id":"\(threadID)","type":"acp","at":"2026-12-06T12:34:02Z",
             "acp":{"id":"\(threadID)","state":"running","assistant":"Checked staging. "}}
            """.utf8)
        )
        let normalized = LiveVoiceContext.normalizeStreamedCloudEvent(rawDelta, sessionID: threadID)
        onEvent?(normalized)
        try await waitUntil { emitted.count == 1 }
        XCTAssertEqual(emitted[0].text, "Checked staging. ")

        // Turn completes and triggers snapshot refresh where full text now lives in messages[] only.
        let sessionRefresh = try JSONDecoder().decode(
            LiveVoiceContext.EventInfo.self,
            from: Data("""
            {"seq":89,"session_id":"\(threadID)","type":"session","at":"2026-12-06T12:34:05Z"}
            """.utf8)
        )
        onEvent?(sessionRefresh)
        try await waitUntil { snapshotIndex == 3 && emitted.count == 2 }
        XCTAssertEqual(emitted.map(\.text), ["Checked staging. ", "Fixed the steer bug."])
        XCTAssertEqual(emitted[1].delegationID, "del-cloud-1")

        // Verify exact-already-sent reply emits no duplicate.
        var alreadySentTask = LiveVoiceTask(id: "req-2", callID: "call-cloud", delegationID: "del-cloud-2")
        alreadySentTask.userMessageSeq = 85
        alreadySentTask.userCreatedAt = "2026-12-06T12:34:00Z"
        alreadySentTask.output["acp_text:\(threadID):live"] = "Checked staging. Fixed the steer bug."
        let completedSnapshot = try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(snapshots[2].utf8))
        XCTAssertTrue(LiveVoiceContext.replyChunks(for: &alreadySentTask, in: completedSnapshot, includeWrittenFallback: true).isEmpty)

        // Verify Local multi-run acp_message turns (where events[] still holds replies) never duplicate via written fallback.
        let localMultiRunJSON = """
        {"session":{"id":"local-1","title":"Local Thread","status":"idle"},
         "messages":[
          {"seq":1,"role":"user","content":"Check files","created_at":"2026-12-06T12:34:00Z",
           "blocks":[{"type":"voice_context","id":"call-local","request_id":"req-3"}]},
          {"seq":2,"role":"assistant","content":"Checking files. Done.","created_at":"2026-12-06T12:34:05Z"}
         ],
         "events":[
          {"seq":10,"session_id":"local-1","type":"acp_message","at":"2026-12-06T12:34:02Z",
           "projection_key":"acp_text:local-1:run1","content":"Checking files. "},
          {"seq":11,"session_id":"local-1","type":"acp_message","at":"2026-12-06T12:34:04Z",
           "projection_key":"acp_text:local-1:run2","content":"Done."},
          {"seq":12,"session_id":"local-1","type":"acp","at":"2026-12-06T12:34:05Z","acp":{"id":"local-1","state":"idle"}}
         ],
         "latest_event_seq":12}
        """
        var localTask = LiveVoiceTask(id: "req-3", callID: "call-local", delegationID: "del-local-1")
        localTask.userMessageSeq = 1
        localTask.userCreatedAt = "2026-12-06T12:34:00Z"
        localTask.output["acp_text:local-1:run1"] = "Checking files. "
        localTask.output["acp_text:local-1:run2"] = "Done."
        let localSnapshot = try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(localMultiRunJSON.utf8))
        XCTAssertTrue(LiveVoiceContext.replyChunks(for: &localTask, in: localSnapshot, includeWrittenFallback: true).isEmpty)
    }

    func testLiveVoiceAdmissionDeduplicatesSecondHandoffOnSameUserTurn() {
        let recorder = LiveVoiceRecorder(callID: "call-dedup-del")
        var submitted: [(id: String, delegationID: String?, text: String)] = []
        let admission = LiveVoiceAdmission(
            recorder: recorder,
            question: { nil },
            submit: { task, text, _ in
                submitted.append((task.id, task.delegationID, text))
            }
        )

        recorder.beginTurn(role: "user", turnID: "u1")
        _ = recorder.accept(.transcript(role: "user", text: "Check inbox", at: nil, turnBased: true, replace: false, userTurnID: "u1"))
        admission.begin("u1")

        // OpenAI FramelessBidi can emit two handoff IDs for the same user_bidi_turn_id;
        // admission must submit once per user turn and admit a genuinely new user turn.
        admission.delegate(LiveVoiceDelegation(id: "item_1", text: "Check inbox", at: nil, turnBased: true, userTurnID: "u1"))
        admission.delegate(LiveVoiceDelegation(id: "item_2", text: "Check inbox", at: nil, turnBased: true, userTurnID: "u1"))
        XCTAssertEqual(submitted.count, 1)
        XCTAssertEqual(submitted[0].id, "u1")
        XCTAssertEqual(submitted[0].delegationID, "item_1")

        recorder.beginTurn(role: "user", turnID: "u2")
        _ = recorder.accept(.transcript(role: "user", text: "Check calendar", at: nil, turnBased: true, replace: false, userTurnID: "u2"))
        admission.begin("u2")
        admission.delegate(LiveVoiceDelegation(id: "item_3", text: "Check calendar", at: nil, turnBased: true, userTurnID: "u2"))
        XCTAssertEqual(submitted.count, 2)
        XCTAssertEqual(submitted[1].id, "u2")
        XCTAssertEqual(submitted[1].delegationID, "item_3")
        XCTAssertEqual(submitted[1].text, "Check calendar")
    }

    func testBargeInTrackerExpiresDeltaOnlySpeakingAfterSilence() {
        var tracker = LiveVoiceBargeInTracker()
        let t0 = ContinuousClock.now
        _ = tracker.onTranscript(role: "assistant", messageID: "a-delta", isFinal: false, now: t0)

        // Speaking 2 seconds after a delta-only assistant chunk (no turn.done) is normal turn-taking, not barge-in.
        let lateUser = tracker.onTranscript(
            role: "user",
            messageID: "u-late",
            isFinal: false,
            now: t0.advanced(by: .seconds(2))
        )
        XCTAssertFalse(lateUser.bargeIn)

        // Speaking within the delta TTL IS a genuine barge-in.
        _ = tracker.onTranscript(role: "assistant", messageID: "a-delta-2", isFinal: false, now: t0.advanced(by: .seconds(3)))
        let interrupt = tracker.onTranscript(
            role: "user",
            messageID: "u-cut",
            isFinal: false,
            now: t0.advanced(by: .milliseconds(3_300))
        )
        XCTAssertTrue(interrupt.bargeIn)
    }

    func testPlayoutEnvelopeFadesOutAndBackInSmoothlyWithoutHardClicks() {
        var envelope = VoicePlayoutEnvelope(sampleRate: 1_000, rampSeconds: 0.01) // 10-sample ramp
        var pcm = [Int16](repeating: 10_000, count: 16)
        let silentOnFadeOut = pcm.withUnsafeMutableBytes { raw -> Bool in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return envelope.process(buffer, ducked: true)
        }
        XCTAssertFalse(silentOnFadeOut)
        XCTAssertEqual(envelope.gain, 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(pcm[0], pcm[4])
        XCTAssertGreaterThan(pcm[4], pcm[8])
        XCTAssertEqual(pcm[9], 0)
        XCTAssertEqual(pcm[15], 0)

        var steadyDucked = [Int16](repeating: 10_000, count: 8)
        let fullySilent = steadyDucked.withUnsafeMutableBytes { raw -> Bool in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return envelope.process(buffer, ducked: true)
        }
        XCTAssertTrue(fullySilent)
        XCTAssertTrue(steadyDucked.allSatisfy { $0 == 0 })

        var fadeIn = [Int16](repeating: 10_000, count: 16)
        let silentOnFadeIn = fadeIn.withUnsafeMutableBytes { raw -> Bool in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return envelope.process(buffer, ducked: false)
        }
        XCTAssertFalse(silentOnFadeIn)
        XCTAssertEqual(envelope.gain, 1.0, accuracy: 0.001)
        XCTAssertLessThan(fadeIn[0], fadeIn[4])
        XCTAssertLessThan(fadeIn[4], fadeIn[9])
        XCTAssertEqual(fadeIn[15], 10_000)
    }

    func testFramelessBidiDelegationWithoutUserTurnDoneDeliversPrimeReplyWhileDesktopObserves() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false

        let primeID = "20261018T161905-35bec390"
        let cached = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove"],
            providers: [.init(id: "openai", label: "OpenAI Account", available: true)],
            serverBotContext: true
        )

        var admittedRequestID: String?
        var admittedCallID: String?
        var replyReady = false
        var desktopObservedReply = false
        var transcriptFlushed = false
        var diagnosticStages: [String] = []
        var sseAttempt = 0
        let (holdSSE, releaseSSE) = AsyncStream<Void>.makeStream()
        defer { releaseSSE.finish() }

        StubBackendURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","voice":"cove","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/\(primeID)/messages":
                if let reqID = admittedRequestID, let callID = admittedCallID {
                    if replyReady {
                        desktopObservedReply = true
                        return (200, Data("""
                        {"session":{"id":"\(primeID)","title":"Prime","source_type":"bot","status":"idle"},
                         "messages":[{"seq":73,"role":"user","content":"Do you have context","created_at":"2026-12-03T04:55:42Z",
                          "blocks":[{"type":"voice_context","id":"\(callID)","request_id":"\(reqID)"}]}],
                         "events":[
                          {"seq":5085,"session_id":"\(primeID)","type":"room_message","at":"2026-12-03T04:55:48Z",
                           "room_message":{"speaker":"bot","bot_id":"\(primeID)","name":"Prime","text":"Yes, I have this chat's context."}},
                          {"seq":5092,"session_id":"\(primeID)","type":"acp","at":"2026-12-03T04:55:52Z",
                           "acp":{"id":"\(primeID)","state":"idle"}}
                         ],
                         "latest_event_seq":5092}
                        """.utf8))
                    }
                    return (200, Data("""
                    {"session":{"id":"\(primeID)","title":"Prime","source_type":"bot","status":"running"},
                     "messages":[{"seq":73,"role":"user","content":"Do you have context","created_at":"2026-12-03T04:55:42Z",
                      "blocks":[{"type":"voice_context","id":"\(callID)","request_id":"\(reqID)"}]}],
                     "events":[],
                     "latest_event_seq":5081}
                    """.utf8))
                }
                return (200, Data("""
                {"session":{"id":"\(primeID)","title":"Prime","source_type":"bot","status":"idle"},
                 "messages":[],"events":[],"latest_event_seq":5080}
                """.utf8))
            case "/v1/sessions/\(primeID)/events":
                sseAttempt += 1
                if sseAttempt == 1 {
                    while !replyReady {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    desktopObservedReply = true
                    let frames =
                        "id: 5085\n"
                        + #"data: {"seq":5085,"session_id":"20261018T161905-35bec390","type":"room_message","at":"2026-12-03T04:55:48Z","room_message":{"speaker":"bot","bot_id":"20261018T161905-35bec390","name":"Prime","text":"Yes, I have this chat's context."}}"#
                        + "\n\n"
                        + "id: 5092\n"
                        + #"data: {"seq":5092,"session_id":"20261018T161905-35bec390","type":"acp","at":"2026-12-03T04:55:52Z","acp":{"id":"20261018T161905-35bec390","state":"idle"}}"#
                        + "\n\n"
                    return (200, Data(frames.utf8))
                }
                for await _ in holdSSE {}
                return (200, Data())
            case "/v1/sessions/\(primeID)/agent/input":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                if let contexts = body["contexts"] as? [[String: Any]] {
                    admittedCallID = contexts.first?["id"] as? String
                    admittedRequestID = contexts.first?["request_id"] as? String
                }
                return (200, Data("{}".utf8))
            case "/v1/sessions/\(primeID)/voice/transcript":
                transcriptFlushed = true
                return (204, Data())
            case "/v1/sessions/\(primeID)/voice/diagnostics":
                if let batch = try JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]] {
                    diagnosticStages.append(contentsOf: batch.compactMap { $0["stage"] as? String })
                }
                return (204, Data())
            default:
                return (204, Data())
            }
        }

        let session = LiveVoiceSession(
            client: client,
            sessionID: primeID,
            endpoints: .local,
            botName: "Prime",
            cachedSettings: cached,
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { peer.isDataChannelOpen }
        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)
        try await waitUntil { session.phase == .listening }

        try peer.emitEvent(["type": "turn.created", "turn": ["id": "turn_u4", "role": "user"]])
        try peer.emitEvent([
            "type": "input_transcript.added",
            "item": ["text": "Do you have context", "user_bidi_turn_id": "turn_u4"]
        ])
        try peer.emitEvent([
            "type": "delegation.created",
            "item": [
                "id": "item_del_4",
                "target": "client",
                "user_bidi_turn_id": "turn_u4",
                "content": [["type": "input_text", "text": "Do you have context"]]
            ]
        ])

        try await waitUntil { admittedRequestID == "turn_u4" }
        try await waitUntil { peer.sentMessages.contains { $0.contains("Agent request accepted") } }

        replyReady = true
        try await waitUntil {
            peer.sentMessages.contains { message in
                message.contains(#""type":"delegation.context.append""#)
                    && message.contains(#""channel":"speakable""#)
                    && message.contains(#""delegation_item_id":"item_del_4""#)
                    && message.contains("Yes, I have this chat's context.")
            }
        }
        XCTAssertTrue(desktopObservedReply)
        try await waitUntil { diagnosticStages.contains("result_available") && diagnosticStages.contains("context_sent") }

        session.dispose()
        try await waitUntil { transcriptFlushed }
    }

    func testBargeInFiresAcrossFramelessBidiAndPublicLiveEventOrderings() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false

        let cached = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove"],
            providers: [.init(id: "openai", label: "OpenAI Account", available: true)],
            serverBotContext: true
        )
        var diagnosticStages: [String] = []
        let (holdSSE, releaseSSE) = AsyncStream<Void>.makeStream()
        defer { releaseSSE.finish() }

        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","voice":"cove","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/prime-barge/messages":
                return (200, Data(#"{"session":{"id":"prime-barge","title":"Prime","source_type":"bot","status":"idle"},"messages":[],"events":[],"latest_event_seq":1}"#.utf8))
            case "/v1/sessions/prime-barge/events":
                for await _ in holdSSE {}
                return (200, Data())
            case "/v1/sessions/prime-barge/voice/diagnostics":
                if let records = try? JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]] {
                    diagnosticStages.append(contentsOf: records.compactMap { $0["stage"] as? String })
                }
                return (204, Data())
            default:
                return (204, Data())
            }
        }

        let session = LiveVoiceSession(
            client: client,
            sessionID: "prime-barge",
            endpoints: .local,
            botName: "Prime",
            cachedSettings: cached,
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { peer.isDataChannelOpen }
        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)
        try await waitUntil { session.phase == .listening }

        // Ordering 1 (real FramelessBidi telemetry): input_transcript.added arrives BEFORE
        // turn.done(assistant) and turn.created(user); barge-in must fire once and not double-trigger.
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "a1", "role": "assistant"]])
        try peer.emitEvent(["type": "output_transcript.added", "item": ["text": "Here is a long explanation"]])
        try peer.emitEvent(["type": "input_transcript.added", "item": ["text": "Hold on", "user_bidi_turn_id": "u1"]])
        XCTAssertEqual(peer.bargeInCount, 1)
        let clearCountDuringInterrupt = peer.bargeInClearCount
        try peer.emitEvent(["type": "output_transcript.added", "item": ["text": " that got cut off"]])
        XCTAssertEqual(peer.bargeInClearCount, clearCountDuringInterrupt)

        try peer.emitEvent(["type": "turn.done", "turn": ["id": "a1", "role": "assistant", "transcript": "Here is a long explanation"]])
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "u1", "role": "user"]])
        XCTAssertEqual(peer.bargeInCount, 1, "turn.created(user) after an already-handled barge-in must not double-trigger")

        // New assistant reply clears barge-in duck immediately so the first syllable fades in cleanly.
        try peer.emitEvent(["type": "turn.done", "turn": ["id": "u1", "role": "user", "transcript": "Hold on"]])
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "a2", "role": "assistant"]])
        XCTAssertGreaterThan(peer.bargeInClearCount, clearCountDuringInterrupt)

        // Ordering 2 (real FramelessBidi telemetry): turn.done(assistant) arrives right BEFORE turn.created(user).
        try peer.emitEvent(["type": "turn.done", "turn": ["id": "a2", "role": "assistant", "transcript": "Sure, what next?"]])
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "u2", "role": "user"]])
        XCTAssertEqual(peer.bargeInCount, 2)

        // Ordering 3 (Public Live API): output delta -> input delta without turn.created/turn.done.
        try peer.emitEvent(["type": "turn.done", "turn": ["id": "u2", "role": "user", "transcript": "Next"]])
        try peer.emitEvent(["type": "session.output_transcript.delta", "delta": "Checking now", "start_ms": 1000])
        try peer.emitEvent(["type": "session.input_transcript.delta", "delta": "Stop", "start_ms": 1200])
        XCTAssertEqual(peer.bargeInCount, 3)

        session.dispose()
        try await waitUntil { diagnosticStages.contains("barge_in_started") }
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @escaping @MainActor () -> Bool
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
}
