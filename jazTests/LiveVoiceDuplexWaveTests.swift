import AppIntents
import AudioToolbox
import AVFAudio
import Foundation
import Synchronization
import XCTest
@testable import jaz

private final class ConnectMetadataURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    override class func responseHeaders(to request: URLRequest) -> [String: String] {
        guard request.url?.path == "/v1/voice/connect" else { return [:] }
        return [
            "X-Jaz-Voice-Provider": "openai-api-key",
            "X-Jaz-Voice-Name": "cedar"
        ]
    }
}

private final class CloudVoiceURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    override class func response(to request: URLRequest) async throws -> (Int, Data) {
        if request.url?.path == "/v1/auth/logout" {
            return (204, Data())
        }
        if handler == nil, request.url?.path.hasSuffix("/voice/diagnostics") == true {
            return (204, Data())
        }
        return try await XCTUnwrap(handler)(request)
    }
}

@MainActor
final class LiveVoiceDuplexWaveTests: XCTestCase {
    override func tearDown() async throws {
        StubBackendURLProtocol.handler = nil
        try await super.tearDown()
    }

    // MARK: - Wave 2: Settings cache + 1-RTT connect + Fast-fail retry

    func testCachedVoiceSettingsSkipsGetSettingsAndSelfHealsFromConnectHeaders() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConnectMetadataURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        let initialCached = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove", "cedar"],
            providers: [
                .init(id: "openai", label: "OpenAI Account", available: true),
                .init(id: "openai-api-key", label: "OpenAI API", available: true)
            ],
            serverBotContext: true
        )
        var savedSettings: [LiveVoiceSettings?] = []
        var settingsGetCount = 0
        var connectClientProvider: String?

        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                settingsGetCount += 1
                XCTFail("Cached valid OpenAI settings must skip GET /v1/settings/voice on the call hot path")
                return (200, Data())
            case "/v1/voice/connect":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                connectClientProvider = body["client_provider"] as? String
                return (201, Data(#"{"provider":"openai-api-key","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/prime-cached/messages":
                return (200, Data(#"{"session":{"id":"prime-cached","title":"Prime","source_type":"bot","status":"idle"},"messages":[],"events":[],"latest_event_seq":5}"#.utf8))
            case "/v1/sessions/prime-cached/events":
                try await Task.sleep(for: .seconds(30))
                return (200, Data())
            default:
                return (204, Data())
            }
        }

        let session = LiveVoiceSession(
            client: client,
            sessionID: "prime-cached",
            botName: "Prime",
            cachedSettings: initialCached,
            onSettingsChanged: { savedSettings.append($0) },
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { session.phase == .listening }
        XCTAssertEqual(settingsGetCount, 0)
        XCTAssertEqual(connectClientProvider, "openai")
        XCTAssertEqual(session.settings?.provider, "openai-api-key")
        XCTAssertEqual(session.settings?.voice, "cedar")
        XCTAssertEqual(savedSettings.last??.provider, "openai-api-key")
        XCTAssertEqual(savedSettings.last??.voice, "cedar")
    }

    func testVoiceSettingsCachePersistsPerEndpointAndClearsOnTokenChange() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "VoiceSettingsCacheTests.\(UUID().uuidString)"))
        let settings = BackendSettings(defaults: defaults)
        let endpointA = "https://alpha.voice.invalid"
        let endpointB = "https://beta.voice.invalid"
        let valueA = LiveVoiceSettings(
            agent: "openai", provider: "openai", voice: "cove", voices: ["cove"],
            providers: [.init(id: "openai", label: "OpenAI", available: true)],
            serverBotContext: true
        )
        let valueB = LiveVoiceSettings(
            agent: "openai", provider: "openai-api-key", voice: "cedar", voices: ["cedar"],
            providers: [.init(id: "openai-api-key", label: "OpenAI API", available: true)],
            serverBotContext: false
        )

        settings.setToken("tok-a", for: endpointA)
        settings.setToken("tok-b", for: endpointB)
        settings.rememberVoiceSettings(valueA, for: endpointA)
        settings.rememberVoiceSettings(valueB, for: endpointB)

        let reloaded = BackendSettings(defaults: defaults)
        XCTAssertEqual(reloaded.cachedVoiceSettings(for: endpointA), valueA)
        XCTAssertEqual(reloaded.cachedVoiceSettings(for: endpointB), valueB)

        reloaded.setToken("tok-a-rotated", for: endpointA)
        XCTAssertNil(reloaded.cachedVoiceSettings(for: endpointA))
        XCTAssertEqual(reloaded.cachedVoiceSettings(for: endpointB), valueB)

        reloaded.removeEndpoint(url: endpointB)
        XCTAssertNil(reloaded.cachedVoiceSettings(for: endpointB))
    }

    func testFastControlRequestRetriesStaleSocketTimeoutWithFreshConnectionHeader() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))

        var attempts = 0
        var connectionHeaders: [String?] = []
        var retriedCount = 0

        StubBackendURLProtocol.handler = { request in
            attempts += 1
            connectionHeaders.append(request.value(forHTTPHeaderField: "Connection"))
            if attempts == 1 {
                throw URLError(.networkConnectionLost)
            }
            return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI","available":true}]}"#.utf8))
        }

        let result: LiveVoiceSettings = try await client.getFast(
            "/v1/settings/voice",
            timeout: 2,
            onRetry: { _ in retriedCount += 1 }
        )
        XCTAssertEqual(result.provider, "openai")
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(retriedCount, 1)
        XCTAssertNil(connectionHeaders[0])
        XCTAssertEqual(connectionHeaders[1], "close")
    }

    // MARK: - Wave 2: 4-State Line Arbiter

    func testLineArbiterStatesFoldingCallerInterruptionAndSettleBreath() async throws {
        var delivered: [LiveVoiceArbiter.Item] = []
        let arbiter = LiveVoiceArbiter(settleDelay: .milliseconds(40)) { item in
            delivered.append(item)
        }

        XCTAssertEqual(arbiter.lineState, .dead)
        XCTAssertFalse(arbiter.canAdmitDelegation(providerDelegation: true))
        XCTAssertTrue(arbiter.canAdmitDelegation(providerDelegation: false))

        // Dead line ignores submissions.
        arbiter.submit(.init(kind: .commentary, key: "dead", text: "ignored", speak: false))
        XCTAssertTrue(delivered.isEmpty)

        // Provider ready -> .free; delivers immediately.
        arbiter.providerReady()
        XCTAssertEqual(arbiter.lineState, .free)
        arbiter.submit(.init(kind: .commentary, key: "ready-note", text: "note", speak: false))
        XCTAssertEqual(delivered.map(\.text), ["note"])
        delivered.removeAll()

        // Assistant speaking -> .busy; updates are owed and folded by key.
        arbiter.assistantTurnStarted(turnID: "a1")
        XCTAssertEqual(arbiter.lineState, .busy)
        arbiter.submit(.init(kind: .commentary, key: "nudge", text: "still checking", speak: false))
        arbiter.submit(.init(kind: .taskResult, key: "task:1", text: "Part 1", speak: true, delegationID: "d1", sourceSeq: 10, appendOnFold: true))
        arbiter.submit(.init(kind: .taskResult, key: "task:1", text: "Part 2", speak: true, delegationID: "d1", sourceSeq: 11, appendOnFold: true))
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(arbiter.owed.count, 2)

        // Caller barges in -> .callers; commentary nudge is dropped, taskResult survives!
        arbiter.userTurnStarted(turnID: "u1")
        XCTAssertEqual(arbiter.lineState, .callers)
        XCTAssertTrue(arbiter.canAdmitDelegation(providerDelegation: true))
        XCTAssertEqual(arbiter.owed.map(\.key), ["task:1"])

        // Caller finishes -> .free -> waits 40ms settle breath -> delivers folded taskResult once.
        arbiter.userTurnEnded(turnID: "u1")
        XCTAssertEqual(arbiter.lineState, .free)
        XCTAssertTrue(delivered.isEmpty, "Must wait the settle breath before speaking")
        try await waitUntil { delivered.count == 1 }
        XCTAssertEqual(delivered.first?.text, "Part 1\nPart 2")
        XCTAssertEqual(delivered.first?.delegationID, "d1")

        // Transport closed -> .dead.
        arbiter.transportClosed()
        XCTAssertEqual(arbiter.lineState, .dead)
    }

    func testNoCallerSpeechGuardRejectsColdStartProviderDelegation() throws {
        let recorder = LiveVoiceRecorder(callID: "call-guard")
        var submitted = 0
        var rejectedReasons: [String] = []
        let arbiter = LiveVoiceArbiter(settleDelay: .zero) { _ in }
        arbiter.providerReady()

        let admission = LiveVoiceAdmission(
            recorder: recorder,
            question: { nil },
            canAdmitProviderDelegation: { arbiter.canAdmitDelegation(providerDelegation: true) },
            onRejectedDelegation: { rejectedReasons.append($0) },
            submit: { _, _, _ in submitted += 1 }
        )

        admission.delegate(LiveVoiceDelegation(id: "d-hallucinated", text: "Check email", at: nil, turnBased: true, userTurnID: nil))
        XCTAssertEqual(submitted, 0)
        XCTAssertEqual(rejectedReasons, ["no-caller-speech"])

        // Once the caller speaks, provider delegation is admitted.
        arbiter.userTurnStarted(turnID: "u1")
        _ = recorder.accept(.transcriptDone(role: "user", text: "Check my email", userTurnID: "u1"))
        arbiter.userTurnEnded(turnID: "u1")
        admission.delegate(LiveVoiceDelegation(id: "d-real", text: "Check my email", at: nil, turnBased: true, userTurnID: "u1"))
        XCTAssertEqual(submitted, 1)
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

        // Exact OpenAI FramelessBidi (ack_filler: false) sequence from live Prime telemetry:
        // turn.created(user) -> input_transcript.added -> delegation.created WITHOUT turn.done(user).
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

        // Prime replies in the shared thread (visible to Desktop UI) while user turn_u4 is still open.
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

        // Dispose while the stub handler is still active so the outbox's end-of-call
        // unfinalized transcript flush completes cleanly before tearDown.
        session.dispose()
        try await waitUntil { transcriptFlushed }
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
        // Monotonically decreasing fade-out across the 10-sample ramp, then zero.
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
        // Late partial for the interrupted assistant message must not clear the duck.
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

        // Ordering 2 (real FramelessBidi telemetry): turn.done(assistant) arrives 10ms BEFORE turn.created(user)
        // with no earlier user partial; barge-in must still fire inside the post-turn handoff window.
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

    // MARK: - Wave 2: Task Stream, Unanswered Question, Recorder & Pipelining

    func testTaskStreamNeverPushesIdleChatContextOrToolSpamAndSuppressesInterimBotAcks() async throws {
        var emitted: [LiveVoiceArbiter.Item] = []
        var onEvent: (@MainActor (LiveVoiceContext.EventInfo) -> Void)?
        var onConnection: (@MainActor (Bool) -> Void)?
        var snapshotReads = 0

        let botSession = """
        {"id":"prime","title":"Prime","source_type":"bot","status":"idle"}
        """
        let initialSnapshotJSON = """
        {"session":\(botSession),"messages":[{"seq":1,"role":"user","content":"Old turn","created_at":"2026-11-29T10:00:00Z"}],"events":[],"latest_event_seq":10}
        """
        let reconnectSnapshotJSON = """
        {"session":\(botSession),"messages":[{"seq":1,"role":"user","content":"Different older turn","created_at":"2026-11-29T10:00:00Z"}],"events":[],"latest_event_seq":12}
        """
        let runningBotSnapshotJSON = """
        {"session":{"id":"prime","title":"Prime","source_type":"bot","status":"running"},
         "messages":[{"seq":2,"role":"user","content":"Find flights","created_at":"2026-11-29T10:05:00Z",
          "blocks":[{"type":"voice_context","id":"call-1","request_id":"req-1"}]}],
         "events":[
          {"seq":13,"session_id":"prime","type":"acp_tool","at":"2026-11-29T10:05:01Z",
           "acp":{"id":"prime","state":"running","tool_calls":[{"id":"t1","title":"search","kind":"web","status":"running"}]}},
          {"seq":14,"session_id":"prime","type":"room_message","at":"2026-11-29T10:05:02Z",
           "room_message":{"speaker":"bot","bot_id":"prime","text":"Let me check flights for you..."}}
         ],"latest_event_seq":14}
        """
        let completedBotSnapshotJSON = """
        {"session":{"id":"prime","title":"Prime","source_type":"bot","status":"idle"},
         "messages":[{"seq":2,"role":"user","content":"Find flights","created_at":"2026-11-29T10:05:00Z",
          "blocks":[{"type":"voice_context","id":"call-1","request_id":"req-1"}]}],
         "events":[
          {"seq":14,"session_id":"prime","type":"room_message","at":"2026-11-29T10:05:02Z",
           "room_message":{"speaker":"bot","bot_id":"prime","text":"Let me check flights for you..."}},
          {"seq":15,"session_id":"prime","type":"room_message","at":"2026-11-29T10:05:05Z",
           "room_message":{"speaker":"bot","bot_id":"prime","text":"Direct flight at 9am for £420."}}
         ],"latest_event_seq":15}
        """

        let snapshots = [initialSnapshotJSON, reconnectSnapshotJSON, runningBotSnapshotJSON, completedBotSnapshotJSON]
        let stream = LiveVoiceTaskStream(
            callID: "call-1",
            readSnapshot: { _ in
                let index = min(snapshotReads, snapshots.count - 1)
                snapshotReads += 1
                return try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(snapshots[index].utf8))
            },
            subscribeEvents: { _, eventHandler, connHandler in
                onEvent = eventHandler
                onConnection = connHandler
                return {}
            },
            emitItem: { emitted.append($0) },
            onState: { _, _, _ in }
        )
        defer { stream.stop() }

        _ = try await stream.loadInitialContext().value
        stream.start()
        onConnection?(true)
        // Simulate 30s SSE disconnect + reconnect while idle: ZERO chatContext blurts!
        onConnection?(false)
        onConnection?(true)
        try await waitUntil { snapshotReads == 2 }
        XCTAssertTrue(emitted.isEmpty, "Idle SSE reconnect must never push chatContext onto the voice line")

        // Follow a delegated bot task: tool spam + interim bot ack must be suppressed while running.
        stream.follow(LiveVoiceTask(id: "req-1", callID: "call-1", delegationID: "del-1"))
        try await waitUntil { snapshotReads == 3 }
        XCTAssertTrue(emitted.isEmpty, "Running bot task must suppress tool spam and interim ack messages")

        // Task completes: emit ONLY the final substantive answer (not the earlier interim ack!).
        let doneEvent = try JSONDecoder().decode(
            LiveVoiceContext.EventInfo.self,
            from: Data(#"{"seq":16,"session_id":"prime","type":"session","at":"2026-11-29T10:05:06Z"}"#.utf8)
        )
        onEvent?(doneEvent)
        try await waitUntil { snapshotReads == 4 && !emitted.isEmpty }
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted.first?.kind, .taskResult)
        XCTAssertEqual(emitted.first?.text, "Direct flight at 9am for £420.")
        XCTAssertEqual(emitted.first?.delegationID, "del-1")
        XCTAssertFalse(emitted.contains { $0.text.contains("Let me check flights") })
        XCTAssertFalse(emitted.contains { $0.text.contains("Recorded agent tool calls") })
        XCTAssertFalse(emitted.contains { $0.text.contains("Current chat context") })
    }

    func testUnansweredQuestionScopesStrictlyToLivePendingPermissions() throws {
        // Historical cancelled permission + bot prose ending in "?" must return nil.
        let historicalJSON = """
        {"session":{"id":"prime","title":"Prime","source_type":"bot","status":"idle"},
         "messages":[{"seq":1,"role":"assistant","content":"Would you like me to check tomorrow?"}],
         "events":[{"seq":2,"session_id":"prime","type":"permission_request","at":"2026-11-29T08:00:00Z",
          "permission":{"id":"old-q","status":"cancelled","questions":[{"question":"Old question?"}]}}],
         "acp_permissions":[],
         "latest_event_seq":2}
        """
        let historical = try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(historicalJSON.utf8))
        XCTAssertNil(LiveVoiceContext.unansweredQuestion(in: historical))

        // Live pending permission with questions must be returned without giant chatContext.
        let pendingJSON = """
        {"session":{"id":"prime","title":"Prime","source_type":"bot","status":"idle"},
         "messages":[],
         "events":[],
         "acp_permissions":[{"id":"live-q","status":"pending","questions":[{"question":"Proceed with booking?"}]}],
         "latest_event_seq":5}
        """
        let pending = try JSONDecoder().decode(LiveVoiceContext.Snapshot.self, from: Data(pendingJSON.utf8))
        let question = try XCTUnwrap(LiveVoiceContext.unansweredQuestion(in: pending))
        XCTAssertEqual(question.id, "live-q")
        XCTAssertTrue(question.text.contains("Proceed with booking?"))
        XCTAssertFalse(question.text.contains("Current chat context"))
    }

    func testLiveVoiceRecorderKeysByUserTurnIDAndPreservesLongCallHistory() {
        let recorder = LiveVoiceRecorder(callID: "call-keys")

        // Two rapid overlapping user turns with distinct IDs must never clobber each other.
        recorder.beginTurn(role: "user", turnID: "u1")
        let u1Partial = recorder.accept(.transcript(role: "user", text: "First ", at: nil, turnBased: true, replace: false, userTurnID: "u1"))
        recorder.beginTurn(role: "user", turnID: "u2")
        let u2Partial = recorder.accept(.transcript(role: "user", text: "Second ", at: nil, turnBased: true, replace: false, userTurnID: "u2"))
        XCTAssertNotEqual(u1Partial?.id, u2Partial?.id)

        // Delayed turn.done for u1 resolves u1 without touching u2.
        let u1Final = recorder.accept(.transcriptDone(role: "user", text: "First complete.", userTurnID: "u1"))
        XCTAssertEqual(u1Final?.id, u1Partial?.id)
        XCTAssertEqual(u1Final?.text, "First complete.")

        // Unfinalized u2 is returned on call-end drain.
        let drained = recorder.drainUnfinalizedMessages()
        XCTAssertEqual(drained.map(\.id), [u2Partial?.id])
        XCTAssertEqual(drained.map(\.text), ["Second "])

        // More than 20 finalized turns are all preserved (no 20-line truncation).
        for index in 1...25 {
            _ = recorder.accept(.transcriptDone(role: "assistant", text: "Turn \(index)", userTurnID: "a-\(index)"))
        }
        XCTAssertEqual(recorder.lines.count, 27)
    }

    func testOpenAIOutputTranscriptWithUserBidiTurnIDDoesNotDuplicateAssistantMessage() throws {
        let recorder = LiveVoiceRecorder(callID: "call-prime")

        let wirePayloads: [[String: Any]] = [
            ["type": "turn.created", "turn": ["id": "turn_user_1", "role": "user"]],
            ["type": "input_transcript.added", "item": ["text": "Hey, how's it going", "user_bidi_turn_id": "turn_user_1"]],
            ["type": "turn.done", "turn": ["id": "turn_user_1", "role": "user", "transcript": "Hey, how's it going"]],
            ["type": "turn.created", "turn": ["id": "turn_asst_1", "role": "assistant"]],
            // OpenAI FramelessBidi sends the user's turn ID in `user_bidi_turn_id` on assistant output transcripts.
            ["type": "output_transcript.added", "item": ["text": "Hey—doing well. What's on your mind?", "user_bidi_turn_id": "turn_user_1"]],
            ["type": "turn.done", "turn": ["id": "turn_asst_1", "role": "assistant", "transcript": "Hey—doing well. What's on your mind?"]],
            // Duplicate turn.done delivery for the same assistant turn must also stay idempotent.
            ["type": "turn.done", "turn": ["id": "turn_asst_1", "role": "assistant", "transcript": "Hey—doing well. What's on your mind?"]],
            // Late partial transcript arriving after user turn finalization must not spawn a duplicate.
            ["type": "input_transcript.added", "item": ["text": "Hey, how's it going", "user_bidi_turn_id": "turn_user_1"]],
        ]

        var assistantIDs: [String] = []
        for payload in wirePayloads {
            let data = try JSONSerialization.data(withJSONObject: payload)
            let wire = try JSONDecoder().decode(OpenAIWireEvent.self, from: data)
            let event = try XCTUnwrap(wire.toLiveVoiceEvent())
            switch event {
            case let .turnStarted(role, id):
                recorder.beginTurn(role: role, turnID: id)
            case .transcript, .transcriptDone:
                if let message = recorder.accept(event), message.role == "assistant" {
                    assistantIDs.append(message.id)
                }
            default:
                XCTFail("Unexpected voice event: \(event)")
            }
        }

        XCTAssertEqual(recorder.lines.count, 2, "Assistant reply must not duplicate when output_transcript.added carries user_bidi_turn_id")
        XCTAssertEqual(recorder.lines.map(\.role), ["user", "assistant"])
        XCTAssertEqual(recorder.lines.map(\.text), ["Hey, how's it going", "Hey—doing well. What's on your mind?"])
        XCTAssertEqual(Set(assistantIDs).count, 1, "Partial, final, and repeated turn.done must reuse the same assistant message ID")
        XCTAssertTrue(recorder.drainUnfinalizedMessages().isEmpty, "No orphaned assistant partial may remain for call-end drain")
    }

    func testOpenAISignalingPipelinesMultiChunkDelegationWithoutSerialRTTStalls() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/voice/connect" {
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            }
            return (204, Data())
        }
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false
        let signaling = OpenAIVoiceSignaling(
            peer: peer,
            client: client,
            provider: .openai,
            expectedBotName: "Prime",
            onEvent: { _ in },
            trace: { _, _ in }
        )
        defer { signaling.dispose() }

        try await signaling.start(sessionID: "pipe", sdp: "v=0\r\noffer", context: "")
        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)

        // 1,200 bytes splits into 3 chunks of <=480 bytes. ALL 3 must be sent
        // immediately back-to-back without waiting for per-chunk ACKs!
        let largeResult = String(repeating: "A", count: 1_200)
        signaling.append(text: largeResult, speak: true, delegationID: "del-pipe", sourceSeq: 99)
        XCTAssertEqual(peer.sentMessages.count, 3, "All 480-byte chunks must pipeline immediately without serial RTT stalls")

        // Acknowledge all 3 chunks cleanly.
        for _ in 0..<3 {
            peer.emitDataChannelMessage(#"{"type":"delegation.context.appended","delegation_item_id":"del-pipe"}"#)
        }
    }

    // MARK: - Wave 3: Duplex Audio, Late-Binding, Retry, Route Policy, Gating & Barge-In

    func testLateBoundVoiceAudioDeviceOverlapsOfferCreation() async throws {
        let device = VoiceAudioDevice(retryDelay: 0.01)
        let transport = NativeWebRTCTransport(audioDevice: device)
        defer { transport.close() }

        // Create offer BEFORE prepareAudio() completes (late binding!).
        let sdp = try await transport.createOffer(withDataChannel: true)
        XCTAssertTrue(sdp.hasPrefix("v=0"))
        XCTAssertTrue(device.isInitialized)
        XCTAssertEqual(device.deviceInputSampleRate, 48_000)
        XCTAssertEqual(device.inputIOBufferDuration, 0.01, accuracy: 0.001)
    }

    func testVoiceAudioDeviceRetriesVoiceProcessingIOBeforeFallback() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to exercise VoiceProcessingIO retry.")
        }
        let vpioAttempts = Atomic(0)
        let device = VoiceAudioDevice(retryDelay: 0.01) { unit, subtype in
            if subtype == kAudioUnitSubType_VoiceProcessingIO {
                let count = vpioAttempts.wrappingAdd(1, ordering: .relaxed).newValue
                if count == 1 {
                    return OSStatus(AVAudioSession.ErrorCode.unspecified.rawValue)
                }
            }
            return AudioOutputUnitStart(unit)
        }
        let prepared = try device.prepare()
        defer { device.close() }
        XCTAssertEqual(vpioAttempts.load(ordering: .relaxed), 2, "Transient 'what' must retry VoiceProcessingIO once")
        XCTAssertEqual(prepared.unitName, "VoiceProcessingIO")
        XCTAssertEqual(prepared.aecMode, .hardwareVoiceProcessing)
        XCTAssertTrue(prepared.retriedVoiceProcessing)
    }

    func testVoiceAudioRoutePolicyRebuildsOnSampleRateChangeAndRestoresSpeakerOnHeadsetUnplug() {
        // Speaker 48 kHz -> Bluetooth HFP 16 kHz must rebuild in place.
        XCTAssertEqual(
            VoiceAudioRoutePolicy.decide(
                reason: .newDeviceAvailable,
                currentSampleRate: 16_000,
                activeSampleRate: 48_000,
                inputStatus: noErr,
                processingIsVoice: true,
                outputPorts: [.bluetoothHFP]
            ),
            .rebuild(reason: "sample_rate_changed")
        )
        // Input render error must trigger rebuild.
        XCTAssertEqual(
            VoiceAudioRoutePolicy.decide(
                reason: .categoryChange,
                currentSampleRate: 48_000,
                activeSampleRate: 48_000,
                inputStatus: kAudio_ParamError,
                processingIsVoice: true,
                outputPorts: [.builtInSpeaker]
            ),
            .rebuild(reason: "input_error")
        )
        // Unplugging headphones dropping to earpiece must restore speaker on VPIO.
        XCTAssertEqual(
            VoiceAudioRoutePolicy.decide(
                reason: .oldDeviceUnavailable,
                currentSampleRate: 48_000,
                activeSampleRate: 48_000,
                inputStatus: noErr,
                processingIsVoice: true,
                outputPorts: [.builtInReceiver]
            ),
            .restoreSpeakerAndReport
        )
        // Isolation classification separates speakerphone from isolated routes.
        XCTAssertTrue(VoiceAudioRoutePolicy.isIsolatedRoute(portTypes: [.bluetoothHFP]))
        XCTAssertTrue(VoiceAudioRoutePolicy.isIsolatedRoute(portTypes: [.headphones]))
        XCTAssertFalse(VoiceAudioRoutePolicy.isIsolatedRoute(portTypes: [.builtInSpeaker]))
    }

    func testSilenceGateZeroesPCMWhenGatedAndSessionUngatesAtProviderReady() async throws {
        // Direct PCM silence gate verification.
        var samples: [Int16] = [1200, -3400, 5600, -7800]
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            VoiceAudioDevice.applySilenceGate(to: &list, gated: false)
        }
        XCTAssertEqual(samples, [1200, -3400, 5600, -7800])
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            VoiceAudioDevice.applySilenceGate(to: &list, gated: true)
        }
        XCTAssertEqual(samples, [0, 0, 0, 0])

        // Session keeps mic gated during connecting and ungates on provider_ready.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI","available":true}]}"#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/gate-test/messages":
                return (200, Data(#"{"session":{"id":"gate-test","title":"Prime","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            default:
                return (204, Data())
            }
        }
        let session = LiveVoiceSession(
            client: client,
            sessionID: "gate-test",
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { peer.isDataChannelOpen }
        XCTAssertTrue(peer.microphoneGated, "Outbound mic must stay gated to silence until provider_ready")
        XCTAssertEqual(peer.readyChimeCount, 0, "Ready chime must not play before listening")
        XCTAssertEqual(session.phase, .connecting)

        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)
        try await waitUntil { session.phase == .listening }
        XCTAssertFalse(peer.microphoneGated, "Outbound mic must ungate on provider_ready")
        XCTAssertEqual(peer.readyChimeCount, 1, "Ready chime must play once when voice becomes ready to listen")
    }

    func testReadyChimeSynthesizesGentleBoundedWaveformAndMixesCleanlyAcrossRenderChunks() {
        let chime48 = VoiceReadyChime.synthesize(sampleRate: 48_000)
        XCTAssertEqual(chime48.count, Int((48_000 * VoiceReadyChime.durationSeconds).rounded()))
        let peak = chime48.map { abs(Int($0)) }.max() ?? 0
        XCTAssertGreaterThan(peak, 500, "Chime must be audible")
        XCTAssertLessThanOrEqual(peak, 6_000, "Chime must stay subtle and non-startling")
        XCTAssertEqual(chime48.first, 0, "Zero-crossing start avoids click")

        let chime16 = VoiceReadyChime.synthesize(sampleRate: 16_000)
        XCTAssertEqual(chime16.count, Int((16_000 * VoiceReadyChime.durationSeconds).rounded()))
        XCTAssertTrue(VoiceReadyChime.synthesize(sampleRate: 0).isEmpty)

        // Mix across 480-sample (10 ms) buffers until cursor returns -1, verifying saturation safety.
        var cursor = 0
        var chunksMixed = 0
        while cursor >= 0 {
            var frame = [Int16](repeating: chunksMixed == 0 ? Int16.max - 10 : 0, count: 480)
            let result = frame.withUnsafeMutableBytes { raw -> (nextCursor: Int, mixed: Bool) in
                let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                return VoiceReadyChime.mix(into: buffer, samples: chime48, cursor: cursor)
            }
            XCTAssertTrue(result.mixed)
            cursor = result.nextCursor
            chunksMixed += 1
        }
        XCTAssertEqual(cursor, -1)
        XCTAssertGreaterThanOrEqual(chunksMixed, 8)
    }

    func testBargeInTriggersPlayoutDuckingAndEmitsOverlapTelemetry() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.simulatedBargeInOverlapMS = 42
        var diagnostics: [[String: Any]] = []

        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI","available":true}]}"#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/barge-test/messages":
                return (200, Data(#"{"session":{"id":"barge-test","title":"Prime","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            case "/v1/sessions/barge-test/events":
                try await Task.sleep(for: .seconds(30))
                return (200, Data())
            case "/v1/sessions/barge-test/voice/diagnostics":
                if let records = try JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]] {
                    diagnostics.append(contentsOf: records)
                }
                return (204, Data())
            default:
                return (204, Data())
            }
        }

        let session = LiveVoiceSession(
            client: client,
            sessionID: "barge-test",
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { session.phase == .listening }

        // Assistant starts speaking, then user barges in.
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "a1", "role": "assistant"]])
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "u1", "role": "user"]])
        XCTAssertEqual(peer.bargeInCount, 1)

        try peer.emitEvent(["type": "turn.done", "turn": ["id": "a1", "role": "assistant", "transcript": "Sure, let me—"]])
        try await waitUntil { diagnostics.contains { $0["stage"] as? String == "barge_in_overlap" } }
        XCTAssertTrue(diagnostics.contains { $0["stage"] as? String == "barge_in_started" })
        let overlap = diagnostics.first { $0["stage"] as? String == "barge_in_overlap" }
        XCTAssertEqual(overlap?["detail"] as? String, "42 ms")
    }

    // MARK: - Cloud Voice Wave 2

    func testCloudVoiceConnectSettingsDelegationTranscriptAndSSEResume() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConnectMetadataURLProtocol.self]
        let client = APIClient(baseURL: "https://cloud-voice.invalid", token: "cloud-jwt", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false

        let cached = LiveVoiceSettings(
            agent: "openai",
            provider: "openai",
            voice: "cove",
            voices: ["cove", "cedar"],
            providers: [
                .init(id: "openai", label: "OpenAI Account", available: true),
                .init(id: "openai-api-key", label: "OpenAI API", available: true),
                .init(id: "claude", label: "Claude Account", available: false, reason: "Claude voice requires Jaz Desktop.")
            ],
            serverBotContext: true
        )

        var settingsGets = 0
        var transcriptBatches: [[[String: Any]]] = []
        var agentInputs: [[String: Any]] = []
        var diagnosticStages: [String] = []
        var sseQueries: [String?] = []
        var sseLastEventIDs: [String?] = []
        var snapshotReads = 0
        var lastRequestID: String?
        var lastCallID: String?
        var sseAttempt = 0
        let (holdSSE, releaseSSE) = AsyncStream<Void>.makeStream()
        defer { releaseSSE.finish() }

        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-jwt")
            let path = request.url?.path ?? ""
            XCTAssertFalse(path.contains("/v1/sessions/"), "Cloud voice must use canonical /v1/threads/ routes, got \(path)")
            XCTAssertNotEqual(path, "/v1/voice/claude/status", "Cloud voice must never probe local Claude relay status")

            switch path {
            case "/v1/settings/voice":
                settingsGets += 1
                return (200, Data(#"""
                {"agent":"openai","provider":"openai-api-key","voice":"cedar","voices":["cedar"],
                 "server_bot_context":true,
                 "providers":[
                   {"id":"openai","label":"OpenAI Account","available":true},
                   {"id":"openai-api-key","label":"OpenAI API","available":true},
                   {"id":"claude","label":"Claude Account","available":false,"reason":"Claude voice requires Jaz Desktop."}
                 ]}
                """#.utf8))
            case "/v1/voice/connect":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                XCTAssertEqual(body["session_id"] as? String, "bot_cloud_1")
                XCTAssertEqual(body["context"] as? String, "")
                return (201, Data(#"{"provider":"openai-api-key","voice":"cedar","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/bot_cloud_1/messages":
                XCTAssertEqual(request.url?.query, "limit=200")
                snapshotReads += 1
                if let reqID = lastRequestID, let callID = lastCallID {
                    return (200, Data("""
                    {"session":{"id":"bot_cloud_1","title":"Prime","slug":"prime","status":"idle","runtime":"acp","source_type":"bot",
                      "created_at":"2026-11-29T10:00:00Z","updated_at":"2026-11-29T10:05:00Z"},
                     "messages":[{"seq":12,"role":"user","content":"Check staging pods","created_at":"2026-11-29T10:05:00Z",
                      "blocks":[{"type":"voice_context","id":"\(callID)","request_id":"\(reqID)"}]}],
                     "events":[{"seq":13,"session_id":"bot_cloud_1","type":"room_message","at":"2026-11-29T10:05:03Z",
                      "room_message":{"speaker":"bot","bot_id":"bot_cloud_1","name":"Prime","text":"Staging pods are all healthy."}}],
                     "latest_event_seq":13}
                    """.utf8))
                }
                return (200, Data(#"""
                {"session":{"id":"bot_cloud_1","title":"Prime","slug":"prime","status":"idle","runtime":"acp","source_type":"bot",
                  "created_at":"2026-11-29T10:00:00Z","updated_at":"2026-11-29T10:00:00Z"},
                 "messages":[],"events":[],"latest_event_seq":11}
                """#.utf8))
            case "/v1/threads/bot_cloud_1/events":
                sseQueries.append(request.url?.query)
                sseLastEventIDs.append(request.value(forHTTPHeaderField: "Last-Event-ID"))
                sseAttempt += 1
                if sseAttempt == 1 {
                    let frame = ": connected\n\n"
                        + "id: 12\n"
                        + "event: room_message\n"
                        + #"data: {"seq":12,"session_id":"bot_cloud_1","type":"room_message","at":"2026-11-29T10:05:00Z","room_message":{"speaker":"user","text":"Check staging pods"}}"#
                        + "\n\n"
                    return (200, Data(frame.utf8))
                }
                for await _ in holdSSE {}
                return (200, Data())
            case "/v1/threads/bot_cloud_1/voice/transcript":
                let batch = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]])
                transcriptBatches.append(batch)
                return (204, Data())
            case "/v1/threads/bot_cloud_1/voice/diagnostics":
                let batch = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]])
                diagnosticStages.append(contentsOf: batch.compactMap { $0["stage"] as? String })
                return (204, Data())
            case "/v1/threads/bot_cloud_1/agent/input":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                agentInputs.append(body)
                lastRequestID = body["client_request_id"] as? String
                if let contexts = body["contexts"] as? [[String: Any]] {
                    lastCallID = contexts.first?["id"] as? String
                }
                return (201, Data(#"{"action":"dispatched"}"#.utf8))
            default:
                return (204, Data())
            }
        }

        var savedSettings: [LiveVoiceSettings?] = []
        let session = LiveVoiceSession(
            client: client,
            sessionID: "bot_cloud_1",
            endpoints: .cloud(sseResume: true),
            botName: "Prime",
            cachedSettings: cached,
            onSettingsChanged: { savedSettings.append($0) },
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }

        session.start()
        try await waitUntil { peer.isDataChannelOpen }
        XCTAssertEqual(settingsGets, 0, "Cached Cloud voice settings must skip GET /v1/settings/voice on connect")
        XCTAssertEqual(session.settings?.provider, "openai-api-key")
        XCTAssertEqual(session.settings?.voice, "cedar")
        XCTAssertEqual(savedSettings.last??.voice, "cedar")

        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)
        try await waitUntil { session.phase == .listening }
        XCTAssertEqual(peer.readyChimeCount, 1)
        try await waitUntil { sseAttempt >= 2 }
        XCTAssertEqual(sseQueries.first, "format=session&after_seq=11")
        XCTAssertEqual(sseLastEventIDs.first, "11")
        XCTAssertEqual(sseQueries.dropFirst().first, "format=session&after_seq=12")
        XCTAssertEqual(sseLastEventIDs.dropFirst().first, "12")

        // Partial transcript must NOT persist; finalized transcript persists to canonical Cloud route.
        try peer.emitEvent(["type": "turn.created", "turn": ["id": "u1", "role": "user"]])
        try peer.emitEvent([
            "type": "input_transcript.added",
            "item": ["text": "Check", "user_bidi_turn_id": "u1"]
        ])
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(transcriptBatches.isEmpty, "Partial transcripts must not post to Cloud before finalization")

        try peer.emitEvent([
            "type": "turn.done",
            "turn": ["id": "u1", "role": "user", "transcript": "Check staging pods"]
        ])
        try await waitUntil { transcriptBatches.count == 1 }
        XCTAssertEqual(transcriptBatches[0].first?["text"] as? String, "Check staging pods")

        // Provider delegation posts to /v1/threads/{id}/agent/input with client_request_id and receives bot result.
        try peer.emitEvent([
            "type": "delegation.created",
            "item": [
                "id": "del-cloud-1",
                "target": "client",
                "user_bidi_turn_id": "u1",
                "content": [["type": "input_text", "text": "Check staging pods"]]
            ]
        ])
        try await waitUntil { agentInputs.count == 1 }
        XCTAssertEqual(agentInputs[0]["message"] as? String, "Check staging pods")
        XCTAssertEqual(agentInputs[0]["client_request_id"] as? String, "u1")
        try await waitUntil { peer.sentMessages.contains { $0.contains("Staging pods are all healthy.") } }
        XCTAssertTrue(diagnosticStages.contains("provider_ready"))

        // loadSettings works on Cloud and never hits local /v1/voice/claude/status.
        await session.loadSettings()
        XCTAssertEqual(settingsGets, 1)
        XCTAssertEqual(session.settings?.provider, "openai-api-key")
    }

    func testCloudNormalThreadStreamedACPEventNormalizesAssistantReply() throws {
        let rawJSON = Data(#"""
        {"seq":21,"session_id":"thr_9","type":"acp","at":"2026-11-29T10:10:00Z",
         "acp":{"id":"thr_9","state":"running","assistant":"Revenue grew 18% YoY."}}
        """#.utf8)
        let decoded = try JSONDecoder().decode(LiveVoiceContext.EventInfo.self, from: rawJSON)
        let normalized = LiveVoiceContext.normalizeStreamedCloudEvent(decoded, sessionID: "thr_9")
        XCTAssertEqual(normalized.type, "acp_message")
        XCTAssertEqual(normalized.content, "Revenue grew 18% YoY.")
        XCTAssertEqual(normalized.projectionKey, "acp_text:thr_9:live")
        XCTAssertEqual(normalized.projectionOp, "replace")
    }

    func testCloudActionButtonStaysBackgroundOnlyAndRespectsVoiceCapability() async throws {
        // Hard requirement: Action Button / Control Center intents must remain strictly background-only.
        XCTAssertFalse(StartJazVoiceIntent.openAppWhenRun)
        XCTAssertFalse(TalkToJazIntent.openAppWhenRun)

        let suiteName = "CloudVoiceActionButtonTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudVoiceURLProtocol.self]
        let transport = URLSession(configuration: configuration)

        let enabledTarget = "https://cloud-voice-on.invalid"
        let disabledTarget = "https://cloud-voice-off.invalid"
        let settings = BackendSettings(defaults: defaults)
        settings.setToken("cloud-tok", for: enabledTarget)
        settings.upsertEndpoint(url: enabledTarget, label: "CAS Cloud", mode: .cloud)
        settings.setToken("cloud-tok-off", for: disabledTarget)
        settings.upsertEndpoint(url: disabledTarget, label: "No Voice Cloud", mode: .cloud)
        defer {
            settings.setToken(nil, for: enabledTarget)
            settings.setToken(nil, for: disabledTarget)
        }

        let (holdSSE, releaseSSE) = AsyncStream<Void>.makeStream()
        defer { releaseSSE.finish() }

        StubBackendURLProtocol.handler = { request in
            let host = request.url?.host ?? ""
            let path = request.url?.path ?? ""
            let voiceCap = host == "cloud-voice-on.invalid"
            switch path {
            case "/v1/auth/me":
                return (200, Data(#"{"ok":true,"user_id":"u1","org_id":"o1","role":"member"}"#.utf8))
            case "/.well-known/jaz-server":
                XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
                return (200, Data("""
                {"ok":true,"mode":"cloud","auth":"oidc","capabilities":{"voice":\(voiceCap),"server_bot_context":\(voiceCap),"sse_resume":true}}
                """.utf8))
            case "/v1/bots":
                return (200, Data(#"""
                {"bots":[{"id":"bot_prime","name":"Prime","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-11-29T10:00:00Z"}]}
                """#.utf8))
            case "/v1/settings/voice":
                return (200, Data(#"""
                {"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"server_bot_context":true,
                 "providers":[{"id":"openai","label":"OpenAI Account","available":true}]}
                """#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","voice":"cove","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/bot_prime/messages":
                return (200, Data(#"{"session":{"id":"bot_prime","title":"Prime","source_type":"bot","status":"idle"},"messages":[],"events":[],"latest_event_seq":4}"#.utf8))
            case "/v1/threads/bot_prime/events":
                for await _ in holdSSE {}
                return (200, Data())
            case "/v1/auth/logout":
                return (204, Data())
            default:
                return (204, Data())
            }
        }

        let connection = ConnectionStore(settings: settings, session: transport)
        let navigation = NavigationStore(defaults: defaults)
        let preferences = AppPreferences(defaults: defaults)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let bots = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
        let system = SystemIntegrationStore(
            connection: connection, navigation: navigation, sessions: sessions,
            bots: bots, preferences: preferences, defaults: defaults, appIsActive: { false }
        )

        let peer = StubVoicePeerTransport()
        let liveVoice = LiveVoiceStore(
            connection: connection, navigation: navigation, sessions: sessions, system: system,
            makeTransport: { peer },
            requestRecordPermission: { true },
            hasRecordPermission: { true },
            cleanStaleActivities: false
        )
        let previousStartVoice = TalkToJazIntent.startVoice
        TalkToJazIntent.startVoice = { try await liveVoice.startPrimaryBot(intentStartedAt: $0) }
        defer {
            liveVoice.endActiveCall()
            TalkToJazIntent.startVoice = previousStartVoice
        }

        // 1) Cloud workspace with voice: true -> background Action Button connects cleanly.
        let connectErr = await connection.connect(rawURL: enabledTarget)
        XCTAssertNil(connectErr)
        XCTAssertTrue(connection.supportsVoice)
        _ = try await StartJazVoiceIntent().perform()
        XCTAssertEqual(liveVoice.activeCall?.sessionID, "bot_prime")
        XCTAssertEqual(liveVoice.activeCall?.voice.phase, .listening)
        XCTAssertEqual(liveVoice.activeCall?.voice.endpoints, .cloud(sseResume: true))
        XCTAssertEqual(connection.cachedPrimaryVoiceBot?.id, "bot_prime")
        XCTAssertEqual(connection.cachedVoiceSettings?.provider, "openai")
        XCTAssertNil(navigation.primaryVoice, "Background Action Button must never queue foreground navigation")
        XCTAssertNil(navigation.route)

        liveVoice.endActiveCall()
        try await waitUntil { !IdleTimerGuard.shared.isIdleTimerDisabled }

        // 2) Cloud workspace with voice: false -> Action Button fails cleanly without starting WebRTC or opening UI.
        let disabledErr = await connection.connect(rawURL: disabledTarget)
        XCTAssertNil(disabledErr)
        XCTAssertFalse(connection.supportsVoice)
        let offerCountBefore = peer.createOfferCalls.count
        do {
            _ = try await StartJazVoiceIntent().perform()
            XCTFail("Expected Action Button to reject Cloud workspace with voice: false")
        } catch let error as LiveVoiceError {
            XCTAssertTrue(error.localizedDescription.contains("Voice isn’t enabled"))
        }
        XCTAssertNil(liveVoice.activeCall)
        XCTAssertEqual(peer.createOfferCalls.count, offerCountBefore)
        XCTAssertNil(navigation.primaryVoice)
        await connection.signOut().value
    }

    // MARK: - Helpers

    private func waitUntil(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for condition")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
