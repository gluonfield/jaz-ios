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
            onState: { _, _ in }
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
