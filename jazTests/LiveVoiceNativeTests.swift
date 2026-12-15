import ActivityKit
import AudioToolbox
import AVFoundation
import Observation
import XCTest
@testable import jaz

private final class VoiceStartupURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    override class func responseHeaders(to request: URLRequest) -> [String: String] {
        guard request.url?.path == "/v1/voice/connect" else { return [:] }
        return ["Server-Timing": "voice_upstream;dur=81.5, voice_auth;dur=oops, sensitive;dur=1"]
    }
}

@MainActor
final class LiveVoiceNativeTests: XCTestCase {
    override func tearDown() async throws {
        StubBackendURLProtocol.handler = nil
        try await super.tearDown()
    }

    func testNativeWebRTCTransportProducesRealAudioAndDataSDPWithoutWebView() async throws {
        let transport = NativeWebRTCTransport()
        defer { transport.close() }
        try await transport.prepareAudio()
        let sdp = try await transport.createOffer(withDataChannel: true)
        XCTAssertTrue(sdp.hasPrefix("v=0"))
        XCTAssertTrue(sdp.contains("m=audio"), "Offer must include an audio media section")
        XCTAssertTrue(sdp.contains("m=application"), "OpenAI offer must include the oai-events data channel")

        do {
            _ = try await transport.createOffer(withDataChannel: true)
            XCTFail("A second offer must not replace the active peer or its audio activation.")
        } catch let error as LiveVoiceError {
            XCTAssertEqual(error.localizedDescription, "This voice connection already has an offer.")
        }

        transport.close()
        do {
            try await transport.prepareAudio()
            XCTFail("A closed peer cannot start its microphone")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testNativeAudioPreparationStartsRemoteIOWhenVoiceProcessingCannotStart() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to exercise the RemoteIO fallback.")
        }
        let device = VoiceAudioDevice { unit, subtype in
            if subtype == kAudioUnitSubType_VoiceProcessingIO {
                return OSStatus(AVAudioSession.ErrorCode.unspecified.rawValue)
            }
            return AudioOutputUnitStart(unit)
        }
        let transport = NativeWebRTCTransport(audioDevice: device)
        defer { transport.close() }
        var preparedUnit: String?
        transport.startupTrace = { stage, detail in
            if stage == "audio_prepared" { preparedUnit = detail.detail }
        }

        try await transport.prepareAudio()
        XCTAssertEqual(preparedUnit, "RemoteIO")
        XCTAssertTrue(device.isRecordingInitialized)
        await transport.close()?.value
    }

    func testCancellingAudioPreparationKeepsTheLeaseUntilHardwareStops() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to exercise audio teardown.")
        }
        let entered = expectation(description: "Audio hardware work entered")
        let release = DispatchSemaphore(value: 0)
        let device = VoiceAudioDevice { unit, subtype in
            if subtype == kAudioUnitSubType_VoiceProcessingIO {
                entered.fulfill()
                guard release.wait(timeout: .now() + 3) == .success else {
                    return kAudioUnitErr_CannotDoInCurrentContext
                }
            }
            return AudioOutputUnitStart(unit)
        }
        let idleTimer = IdleTimerGuard { _ in }
        let client = APIClient(baseURL: "https://voice.invalid", token: "")
        let call = LiveVoiceSession(
            client: client, sessionID: "cancel-capture", idleTimerGuard: idleTimer,
            makeTransport: { NativeWebRTCTransport(audioDevice: device) }, requestRecordPermission: { true }
        )
        defer {
            release.signal()
            call.dispose()
        }

        call.start()
        await fulfillment(of: [entered], timeout: 3)
        call.dispose()
        XCTAssertEqual(call.phase, .off)
        XCTAssertEqual(idleTimer.activeCount, 1)
        release.signal()
        try await waitUntil { idleTimer.activeCount == 0 }
        XCTAssertFalse(device.isRecordingInitialized)
    }

    func testBotConnectChecksEchoedIdentityWithoutUpdatingOrLoggingThePrompt() async throws {
        for (sessionID, botName, provider, role) in [
            ("prime-thread", "Prime", "openai", "the voice of this Jaz conversation."),
            ("other-bot-thread", "Other, Bot", "openai-api-key", "a natural, concise voice companion.")
        ] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubBackendURLProtocol.self]
            let transportSession = URLSession(configuration: configuration)
            let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
            let peer = StubVoicePeerTransport()
            peer.autoStartOnAnswer = false
            let session = LiveVoiceSession(
                client: client,
                sessionID: sessionID,
                makeTransport: { peer },
                requestRecordPermission: { true }
            )
            defer { session.dispose() }
            var diagnostics: [[String: Any]] = []
            StubBackendURLProtocol.handler = { request in
                switch request.url?.path {
                case "/v1/settings/voice":
                    return (200, Data("""
                    {"agent":"openai","provider":"\(provider)","voice":"cove","voices":["cove"],"providers":[{"id":"\(provider)","label":"OpenAI","available":true}]}
                    """.utf8))
                case "/v1/threads/\(sessionID)/messages":
                    XCTAssertEqual(request.url?.query, "limit=200")
                    return (200, Data("""
                    {"session":{"id":"\(sessionID)","title":"\(botName)","source_type":"bot","status":"idle"},"latest_event_seq":0}
                    """.utf8))
                case "/v1/voice/connect":
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                    let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                    XCTAssertEqual(body?["session_id"] as? String, sessionID)
                    XCTAssertNil(body?["model"], "The backend owns the provider model")
                    XCTAssertNil(body?["instructions"], "The backend assembles the voice prompt")
                    XCTAssertTrue((body?["sdp"] as? String)?.hasPrefix("v=0") == true)
                    XCTAssertTrue((body?["context"] as? String)?.contains("Thread: \(botName)") == true)
                    return (201, Data(#"{"provider":"\#(provider)","sdp":"v=0\r\nanswer"}"#.utf8))
                case "/v1/threads/\(sessionID)/voice/diagnostics":
                    let records = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]])
                    diagnostics.append(contentsOf: records)
                    return (204, Data())
                default:
                    return (200, Data())
                }
            }
            session.start()
            try await waitUntil { peer.isDataChannelOpen }
            let instructions = "You are \(botName), \(role) Private fixture prompt."
            try peer.emitEvent(["type": "session.created", "session": ["instructions": instructions]])
            let wrongName = provider == "openai" ? "ChatGPT" : "\(botName), Guest"
            try peer.emitEvent(["type": "session.updated", "session": ["instructions": "You are \(wrongName), \(role) \(instructions)"]])
            XCTAssertEqual(session.phase, .connecting)
            try peer.emitEvent(["type": "session.started", "session": ["instructions": instructions]])
            XCTAssertEqual(session.phase, .listening)
            XCTAssertEqual(peer.createOfferCalls, [true])
            XCTAssertTrue(peer.sentMessages.isEmpty, "iOS must leave the backend's instructions in place")

            peer.emitDataChannelMessage(#"{"type":"session.updated","session":{"instructions":null}}"#)
            try await waitUntil {
                diagnostics.filter { $0["stage"] as? String == "startup_instructions_identity" }.count == 4
            }
            let identityChecks = diagnostics.filter { $0["stage"] as? String == "startup_instructions_identity" }
            XCTAssertEqual(identityChecks.compactMap { $0["detail"] as? String },
                           ["session.created match", "session.updated mismatch", "session.started match", "session.updated missing"])
            let serialized = try JSONSerialization.data(withJSONObject: diagnostics)
            XCTAssertFalse(String(decoding: serialized, as: UTF8.self).contains(botName))
            XCTAssertFalse(String(decoding: serialized, as: UTF8.self).contains("Private fixture prompt"))
        }
    }

    func testServerBotContextConnectsWhileSnapshotIsPendingAndReplaysFromItsCursor() async throws {
        let settingsRequested = expectation(description: "Settings start before audio preparation completes")
        let snapshotRequested = expectation(description: "The transcript request starts before SDP")
        let replayStarted = expectation(description: "Replay resumes at the snapshot checkpoint")
        let (audioGate, releaseAudio) = AsyncStream<Void>.makeStream()
        let (snapshotGate, releaseSnapshot) = AsyncStream<Void>.makeStream()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceStartupURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let peer = StubVoicePeerTransport()
        peer.audioPreparation = { [weak peer] in
            peer?.startupTrace?("audio_preparation_started", LiveVoiceTraceDetail())
            for await _ in audioGate {}
            peer?.startupTrace?("audio_prepared", LiveVoiceTraceDetail())
        }
        let voice = LiveVoiceSession(
            client: client, sessionID: "fast-bot", botName: "Prime",
            makeTransport: { peer }, requestRecordPermission: { true }
        )
        defer {
            releaseAudio.finish()
            releaseSnapshot.finish()
            voice.dispose()
        }
        var replayAfter: String?
        var snapshotReads = 0
        var diagnostics: [[String: Any]] = []
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                settingsRequested.fulfill()
                return (200, Data(#"""
                {"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"server_bot_context":true,
                 "providers":[{"id":"openai","label":"OpenAI","available":true}]}
                """#.utf8))
            case "/v1/threads/fast-bot/messages":
                snapshotReads += 1
                if snapshotReads == 1 {
                    snapshotRequested.fulfill()
                    for await _ in snapshotGate {}
                    return (503, Data())
                }
                return (200, Data(#"""
                {"session":{"id":"fast-bot","title":"Prime","slug":"prime","runtime":"acp","status":"idle",
                 "source_type":"bot","created_at":"2026-11-09T08:00:00Z","updated_at":"2026-11-09T09:00:00Z"},
                 "messages":[],"events":[],"latest_event_seq":40}
                """#.utf8))
            case "/v1/voice/connect":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: String])
                XCTAssertEqual(body["session_id"], "fast-bot")
                XCTAssertEqual(body["context"], "")
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/fast-bot/events":
                if replayAfter == nil {
                    replayAfter = request.url?.query
                    replayStarted.fulfill()
                }
                try await Task.sleep(for: .seconds(30))
                return (200, Data())
            case "/v1/threads/fast-bot/voice/diagnostics":
                let records = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [[String: Any]])
                diagnostics.append(contentsOf: records)
                return (204, Data())
            default:
                return (204, Data())
            }
        }

        voice.start()
        await fulfillment(of: [settingsRequested, snapshotRequested], timeout: 3)
        try await waitUntil { peer.createOfferCalls == [true] }
        XCTAssertTrue(peer.receivedAnswers.isEmpty, "Remote answer must wait for audio preparation to finish")
        releaseAudio.finish()
        try await waitUntil { voice.phase == .listening }
        XCTAssertNil(voice.initialHistory)
        XCTAssertNil(replayAfter)
        releaseSnapshot.finish()
        await fulfillment(of: [replayStarted], timeout: 3)
        XCTAssertEqual(replayAfter, "format=session&after_seq=40")
        XCTAssertEqual(voice.initialHistory?.session.id, "fast-bot")
        XCTAssertTrue(peer.sentMessages.isEmpty, "Recovering the snapshot must not resend the server's startup context")

        try await waitUntil { diagnostics.contains { $0["stage"] as? String == "provider_ready" } }
        for stage in ["audio_prepared", "sdp_post_started", "sdp_response", "first_outbound_rtp", "provider_ready"] {
            XCTAssertNotNil(diagnostics.first { $0["stage"] as? String == stage }?["elapsed_ms"])
        }
        XCTAssertEqual(diagnostics.first { $0["stage"] as? String == "server_voice_upstream" }?["detail"] as? String, "81.5 ms")
        XCTAssertEqual(diagnostics.first { $0["stage"] as? String == "startup_instructions_identity" }?["detail"] as? String,
                       "session.started unverified_by_protocol")
        XCTAssertFalse(diagnostics.contains { $0["stage"] as? String == "server_sensitive" })
    }

    func testEarlyOfferRequiresAUsableBundledAudioCandidate() {
        let base = "v=0\r\na=group:BUNDLE 0 1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n"
        for address in ["10.0.0.2", "2001:db8::2"] {
            XCTAssertTrue(NativeWebRTCTransport.hasViableBundledAudioCandidate(
                base + "a=candidate:1 1 UDP 123 \(address) 4321 typ host\r\n"
            ))
        }
        XCTAssertTrue(NativeWebRTCTransport.hasViableBundledAudioCandidate(
            base + "a=candidate:1 1 udp 123 198.51.100.4 4321 typ srflx\r\n"
        ))
        for address in ["127.0.0.1", "169.254.1.1", "0.0.0.0", "fe80::1", "fd00::2", "::1", "hidden.local"] {
            XCTAssertFalse(NativeWebRTCTransport.hasViableBundledAudioCandidate(
                base + "a=candidate:1 1 UDP 123 \(address) 4321 typ host\r\n"
            ))
        }
        XCTAssertFalse(NativeWebRTCTransport.hasViableBundledAudioCandidate(
            base + "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=candidate:1 1 UDP 123 10.0.0.2 4321 typ host\r\n"
        ))
    }

    func testMicrophoneLevelIsSeparateFromPlaybackAndClearsOnFailure() async throws {
        let fixture = try await connectedVoice { _ in (204, Data()) }
        defer { fixture.dispose() }
        fixture.peer.emitLevels(level: 0.8, microphone: 0.0)
        XCTAssertEqual(fixture.session.level, 0.8)
        XCTAssertEqual(fixture.session.microphoneLevel, 0.0)
        fixture.peer.emitLevels(level: 0.8, microphone: 0.2)
        XCTAssertEqual(fixture.session.microphoneLevel, 0.2)
        fixture.peer.onConnectionFailed?("The microphone could not start.")
        XCTAssertTrue(fixture.session.error.contains("The microphone could not start."))
        XCTAssertEqual(fixture.session.level, 0)
        XCTAssertEqual(fixture.session.microphoneLevel, 0)
        XCTAssertTrue(fixture.peer.closed)
    }

    func testEndingBeforeSignalingCompletesImmediately() {
        let peer = StubVoicePeerTransport()
        let session = LiveVoiceSession(
            client: APIClient(baseURL: "https://voice.invalid", token: ""),
            sessionID: UUID().uuidString,
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        session.start()
        session.end()
        XCTAssertEqual(session.phase, .off)
        XCTAssertTrue(peer.closed)
        session.dispose()
    }

    func testDesktopRelayAvailabilityAndProviderSettingsRecoveryBeforeCapture() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let peer = StubVoicePeerTransport()
        let session = LiveVoiceSession(
            client: client,
            sessionID: "unsupported-voice",
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { session.dispose() }
        var paths: [String] = []
        var selectedProvider = "claude"
        var desktopAvailable = false
        var rejectAdditionalReads = false
        StubBackendURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/voice/diagnostics") == true {
                return (204, Data())
            }
            paths.append(request.url?.path ?? "")
            if request.url?.path == "/v1/voice/claude/status" {
                return (200, try JSONSerialization.data(withJSONObject: ["available": desktopAvailable, "reason": "Connect your Jaz desktop app to use Claude voice."]))
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (200, self.emptySnapshot(sessionID: "unsupported-voice", title: "Test"))
            }
            XCTAssertEqual(request.url?.path, "/v1/settings/voice")
            if request.httpMethod == "GET", rejectAdditionalReads {
                return (503, Data("{\"error\":\"A follow-up read is unavailable\"}".utf8))
            }
            if request.httpMethod == "PUT" {
                let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: String]
                selectedProvider = try XCTUnwrap(body?["provider"])
                XCTAssertEqual(body?["agent"], selectedProvider == "claude" ? "claude" : "openai")
            }
            if selectedProvider == "openai" {
                return (200, self.supportedVoiceSettings)
            }
            return (200, Data("""
            {"agent":"claude","provider":"claude","voice":"buttery","voices":["buttery"],"providers":[{"id":"claude","label":"Claude Account","available":true},{"id":"openai","label":"OpenAI Account","available":true}]}
            """.utf8))
        }
        session.start()
        try await waitUntil { session.phase != .connecting }
        XCTAssertEqual(session.phase, .error)
        XCTAssertEqual(session.error, "Connect your Jaz desktop app to use Claude voice.")
        XCTAssertTrue(peer.createOfferCalls.isEmpty, "An unavailable relay must stop before creating a WebRTC offer")
        XCTAssertEqual(session.settings?.providers.first?.available, false)
        XCTAssertEqual(session.settings?.providers.last?.available, true)

        rejectAdditionalReads = true
        await session.updateSettings(provider: "openai", voice: "")
        XCTAssertEqual(session.settings?.provider, "openai")
        XCTAssertNil(session.settings?.unavailableReason, "Choosing a supported connection must restore Reconnect")
        XCTAssertTrue(session.settingsError.isEmpty)
        desktopAvailable = true
        await session.updateSettings(provider: "claude", voice: "")
        XCTAssertEqual(session.settings?.agent, "claude")
        XCTAssertEqual(session.settings?.provider, "claude")
        XCTAssertEqual(session.settings?.providers.first?.available, true)
        XCTAssertNil(session.settings?.unavailableReason, "The connected desktop relay must enable Claude on iOS")
    }

    func testTranscript204PreservesLatestVersionAcrossInflightSave() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let outbox = LiveVoiceTranscriptOutbox(client: client, sessionID: "thread", directory: directory)
        let firstStarted = expectation(description: "first transcript reached server")
        var writes: [[LiveVoiceMessage]] = []
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/voice/transcript")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            writes.append(try JSONDecoder().decode([LiveVoiceMessage].self, from: request.bodyData()))
            if writes.count == 1 {
                firstStarted.fulfill()
                try await Task.sleep(for: .milliseconds(100))
            }
            return (204, Data())
        }
        let partial = LiveVoiceMessage(id: "turn", callID: "call", role: "user", text: "Hello", at: "2026-09-12T14:00:00Z")
        var final = partial
        final.text = "Hello, this is the final version."
        try outbox.enqueue([partial])
        let saving = Task { try await outbox.flush() }
        await fulfillment(of: [firstStarted], timeout: 2)
        try outbox.enqueue([final])
        try await saving.value
        XCTAssertEqual(writes, [[partial], [final]])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testPermanentFailureKeepsJournalForExplicitRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let message = LiveVoiceMessage(id: "turn", callID: "call", role: "assistant", text: "Saved after reconnect", at: "2026-09-12T14:00:00Z")
        var writes = 0
        StubBackendURLProtocol.handler = { _ in
            writes += 1
            return (401, Data("{\"error\":\"Pairing expired\"}".utf8))
        }
        let failed = LiveVoiceTranscriptOutbox(client: client, sessionID: "retry", directory: directory)
        do {
            try failed.enqueue([message])
            try await failed.flush()
            XCTFail("Expected rejected authentication")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Pairing expired")
        }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(try JSONDecoder().decode([LiveVoiceMessage].self, from: request.bodyData()), [message])
            return (204, Data())
        }
        let restored = LiveVoiceTranscriptOutbox(client: client, sessionID: "retry", directory: directory)
        try await restored.flush()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testSharedOutboxUsesRefreshedDeviceCredentials() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let network = URLSession(configuration: configuration)
        let sessionID = UUID().uuidString
        let old = APIClient(baseURL: "https://voice.invalid", token: "old-device", session: network)
        let replacement = APIClient(baseURL: "https://voice.invalid", token: "new-device", session: network)
        let outbox = LiveVoiceTranscriptOutbox.shared(client: old, sessionID: sessionID)
        var credentials: [String] = []
        StubBackendURLProtocol.handler = { request in
            let credential = request.value(forHTTPHeaderField: "Authorization") ?? ""
            credentials.append(credential)
            return credential == "Bearer new-device" ? (204, Data()) : (401, Data())
        }
        let message = LiveVoiceMessage(id: "turn", callID: "call", role: "user", text: "Retained after pairing", at: "2026-09-12T14:00:00Z")
        do {
            try outbox.enqueue([message])
            try await outbox.flush()
            XCTFail("Expected the old device credential to fail")
        } catch {
            XCTAssertTrue(error is APIError)
        }
        let reused = LiveVoiceTranscriptOutbox.shared(client: replacement, sessionID: sessionID)
        XCTAssertTrue(outbox === reused)
        try await reused.flush()
        XCTAssertEqual(credentials, ["Bearer old-device", "Bearer new-device"])
    }

    func testTranscriptPersistsFinalizedAndEndOfCallOnlyWhileUpdatingLiveCaptionsInMemory() async throws {
        var writes: [[LiveVoiceMessage]] = []
        let finalSaved = expectation(description: "final saved immediately")
        let closeSaved = expectation(description: "unfinalized partial saved on close")
        let expected = [finalSaved, closeSaved]
        let fixture = try await connectedVoice { request in
            writes.append(try JSONDecoder().decode([LiveVoiceMessage].self, from: request.bodyData()))
            if writes.count <= expected.count {
                expected[writes.count - 1].fulfill()
            }
            return (204, Data())
        }
        defer { fixture.dispose() }

        try fixture.peer.emitEvent(["type": "input_transcript.added", "item": ["text": "Keep"]])
        try await Task.sleep(for: .milliseconds(80))
        try fixture.peer.emitEvent(["type": "input_transcript.added", "item": ["text": " these words"]])
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertEqual(fixture.session.messages.last?.text, "Keep these words", "Partials stay live in memory for UI captions")
        XCTAssertTrue(writes.isEmpty, "Partial deltas must not hit /voice/transcript")

        try fixture.peer.emitEvent(["type": "turn.done", "turn": ["role": "user", "transcript": "Keep these final words."]])
        await fulfillment(of: [finalSaved], timeout: 1)
        XCTAssertEqual(writes.first?.first?.text, "Keep these final words.")

        try fixture.peer.emitEvent(["type": "input_transcript.added", "item": ["text": "One last partial"]])
        XCTAssertEqual(fixture.session.messages.last?.text, "One last partial")
        fixture.session.end()
        await fulfillment(of: [closeSaved], timeout: 1)
        try await fixture.outbox.flush()
        XCTAssertEqual(writes.last?.first?.text, "One last partial")
        XCTAssertEqual(writes.count, 2)
    }

    func testTypedInputUsesNativeTranscriptOutboxAndAgentInput() async throws {
        let saved = expectation(description: "Typed transcript persisted by native outbox")
        let admitted = expectation(description: "Typed text reached agent input")
        var message: LiveVoiceMessage?
        var context: [String: Any]?
        let fixture = try await connectedVoice(inputResponse: { request in
            let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
            XCTAssertEqual(body?["text"] as? String, "Include these typed words.")
            context = (body?["contexts"] as? [[String: Any]])?.first
            XCTAssertNil(body?["client_request_id"])
            XCTAssertFalse(try XCTUnwrap(context?["request_id"] as? String).isEmpty)
            admitted.fulfill()
            return (200, Data())
        }) { request in
            message = try JSONDecoder().decode([LiveVoiceMessage].self, from: request.bodyData()).first
            saved.fulfill()
            return (204, Data())
        }
        defer { fixture.dispose() }

        let accepted = await fixture.session.sendText("  Include these typed words.  ")
        XCTAssertTrue(accepted)
        await fulfillment(of: [saved, admitted], timeout: 3)
        try await fixture.outbox.flush()
        XCTAssertEqual(message?.text, "Include these typed words.")
        XCTAssertEqual(context?["type"] as? String, "voice")
        XCTAssertEqual(context?["id"] as? String, message?.callID)
        XCTAssertEqual(fixture.session.messages.last?.id, message?.id)
    }

    func testNativeTranscriptRetryContinuesAfterScreenDisposal() async throws {
        var writes = 0
        let saved = expectation(description: "transcript recovered after dismissal")
        let fixture = try await connectedVoice { _ in
            writes += 1
            if writes == 1 {
                return (503, Data("{\"error\":\"Offline\"}".utf8))
            }
            saved.fulfill()
            return (204, Data())
        }
        let failed = expectation(description: "transcript failure reaches the session")
        withObservationTracking {
            _ = fixture.session.error
        } onChange: {
            failed.fulfill()
        }
        try fixture.peer.emitEvent(["type": "turn.done", "turn": ["role": "user", "transcript": "Preserve this on dismissal"]])
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(fixture.session.error.contains("Offline"))
        let recovered = expectation(description: "transcript recovery reaches the session")
        withObservationTracking {
            _ = fixture.session.error
        } onChange: {
            recovered.fulfill()
        }
        fixture.session.dispose()
        await fulfillment(of: [saved, recovered], timeout: 3)
        XCTAssertEqual(writes, 2)
        XCTAssertTrue(fixture.session.error.isEmpty)
    }

    func testSettingsFailureSurvivesOrdinaryTransportState() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let session = LiveVoiceSession(client: client, sessionID: UUID().uuidString, makeTransport: { StubVoicePeerTransport() })
        defer { session.dispose() }
        StubBackendURLProtocol.handler = { _ in
            (503, Data("{\"error\":\"Voices unavailable\"}".utf8))
        }
        await session.loadSettings()
        XCTAssertEqual(session.settingsError, "Voices unavailable")
        XCTAssertFalse(session.settingsBusy)
        XCTAssertTrue(session.error.isEmpty)
        XCTAssertNil(session.settings)
        StubBackendURLProtocol.handler = { _ in
            (200, Data("{\"agent\":\"openai\",\"provider\":\"openai\",\"voice\":\"cedar\",\"voices\":[\"cedar\"],\"providers\":[]}".utf8))
        }
        await session.loadSettings()
        XCTAssertEqual(session.settings?.voice, "cedar")
        XCTAssertTrue(session.settingsError.isEmpty)
        XCTAssertFalse(session.settingsBusy)
    }

    func testNativeTranscriptBatchLimitsAndLateFinal() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let outbox = LiveVoiceTranscriptOutbox(client: client, sessionID: "limits", directory: directory)
        var writes: [[LiveVoiceMessage]] = []
        StubBackendURLProtocol.handler = { request in
            let data = try request.bodyData()
            XCTAssertLessThanOrEqual(data.count, 256 * 1024)
            let batch = try JSONDecoder().decode([LiveVoiceMessage].self, from: data)
            XCTAssertLessThanOrEqual(batch.count, 32)
            writes.append(batch)
            return (204, Data())
        }
        let entries = (0..<35).map { index in
            LiveVoiceMessage(id: "\(index)", callID: "call", role: "user", text: "Words", at: "2026-09-12T14:00:00Z")
        }
        try outbox.enqueue(entries)
        let journal = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try JSONDecoder().decode([LiveVoiceMessage].self, from: Data(contentsOf: journal)), entries)
        try await outbox.flush()
        XCTAssertEqual(writes.map(\.count), [32, 3])
        XCTAssertEqual(writes.flatMap { $0 }, entries)
        writes.removeAll()
        let unicode = (0..<5).map { index in
            LiveVoiceMessage(id: "\(index)", callID: "unicode", role: "user", text: String(repeating: "🗣", count: 14000), at: "2026-09-12T14:00:00Z")
        }
        try outbox.enqueue(unicode)
        try await outbox.flush()
        XCTAssertEqual(writes.map(\.count), [4, 1])
        XCTAssertEqual(writes.flatMap { $0 }, unicode)
        writes.removeAll()
        outbox.flushPending()
        let late = LiveVoiceMessage(id: "late", callID: "closing", role: "user", text: "Late final", at: "2026-09-12T14:00:00Z")
        try outbox.enqueue([late], final: true)
        for _ in 0..<20 where writes.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(writes, [[late]])
        try await outbox.flush()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testShortcutReportsTheExactStepsWhenBothAudioUnitsFailToStart() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to exercise audio-unit startup.")
        }
        let device = VoiceAudioDevice { _, _ in OSStatus(AVAudioSession.ErrorCode.unspecified.rawValue) }
        let sessionID = UUID().uuidString
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture")
        let session = LiveVoiceSession(client: client, sessionID: sessionID, makeTransport: {
            NativeWebRTCTransport(audioDevice: device)
        })
        defer { session.dispose() }
        var reason = ""
        do {
            try await session.startFromShortcut(hasRecordPermission: true)
            XCTFail("Audio-unit startup failure was ignored")
        } catch {
            reason = error.localizedDescription
            XCTAssertTrue(reason.contains("RemoteIO AudioOutputUnitStart failed (2003329396 'what')"), reason)
            XCTAssertTrue(reason.contains("VoiceProcessingIO AudioOutputUnitStart failed (2003329396 'what')"), reason)
        }
        XCTAssertEqual(session.phase, .error)
        func activity() -> Activity<ConversationActivity>? {
            Activity<ConversationActivity>.activities.first { $0.attributes.conversationID == sessionID }
        }
        try await waitUntil { activity()?.content.state.status == .error }
        let failureActivity = try XCTUnwrap(activity())
        XCTAssertEqual(failureActivity.content.state.detail, reason)
    }

    func testRealMicrophoneAndRemoteAudioStayConnectedUntilExplicitEnd() async throws {
        guard let peerAddress = ProcessInfo.processInfo.environment["JAZ_VOICE_TEST_PEER_URL"],
              let peerURL = URL(string: peerAddress) else {
            throw XCTSkip("Set JAZ_VOICE_TEST_PEER_URL to a local WebRTC fixture's offer endpoint for the connected-media probe.")
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to run the connected-media probe.")
        }
        struct PeerStatus: Decodable {
            struct Event: Decodable {
                let microphoneFramesReceived: Int?
            }

            let events: [[Event]]
        }
        let statusURL = peerURL.deletingLastPathComponent().appending(path: "status")
        func peerStatus() async throws -> PeerStatus {
            let (data, _) = try await URLSession.shared.data(from: statusURL)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(PeerStatus.self, from: data)
        }
        var offerURL = peerURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let session = LiveVoiceSession(client: client, sessionID: "connected-media")
        let fallback = LiveVoiceSession(client: client, sessionID: "connected-media", makeTransport: {
            let device = VoiceAudioDevice { unit, subtype in
                if subtype == kAudioUnitSubType_VoiceProcessingIO {
                    return OSStatus(AVAudioSession.ErrorCode.unspecified.rawValue)
                }
                return AudioOutputUnitStart(unit)
            }
            return NativeWebRTCTransport(audioDevice: device)
        })
        defer {
            session.dispose()
            fallback.dispose()
        }
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, self.supportedVoiceSettings)
            }
            if request.url?.path == "/v1/voice/connect" {
                let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                let offer = try XCTUnwrap(body?["sdp"] as? String)
                var fixtureRequest = URLRequest(url: offerURL)
                fixtureRequest.httpMethod = "POST"
                fixtureRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                fixtureRequest.httpBody = try JSONSerialization.data(withJSONObject: ["sdp": offer])
                let (answer, response) = try await URLSession.shared.data(for: fixtureRequest)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
                return (201, answer)
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (200, self.emptySnapshot(sessionID: "connected-media", title: "Connected media"))
            }
            return (200, Data())
        }
        for (call, background) in [(session, true), (fallback, true), (session, false), (fallback, false)] {
            let priorCalls = try await peerStatus().events.count
            if background {
                try await call.startFromShortcut(hasRecordPermission: true)
            } else {
                call.start()
                try await waitUntil(timeout: .seconds(8)) { call.phase != .connecting }
            }
            XCTAssertEqual(call.phase, .listening, call.error)
            let deadline = ContinuousClock.now + .seconds(5)
            var receivedMicrophoneFrames = false
            while ContinuousClock.now < deadline {
                receivedMicrophoneFrames = try await peerStatus().events.dropFirst(priorCalls).joined().contains {
                    ($0.microphoneFramesReceived ?? 0) > 0
                }
                if receivedMicrophoneFrames { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(receivedMicrophoneFrames, "The peer must receive microphone audio before the call ends.")
            call.toggleMute()
            XCTAssertTrue(call.muted)
            call.toggleMute()
            XCTAssertFalse(call.muted)
            call.toggleSpeaker()
            XCTAssertTrue(call.speakerMuted)
            call.toggleSpeaker()
            XCTAssertFalse(call.speakerMuted)
            call.end()
            try await waitUntil { call.phase == .off }
        }

        offerURL = peerURL.appending(queryItems: [URLQueryItem(name: "microphone", value: "off")])
        do {
            try await fallback.startFromShortcut(hasRecordPermission: true)
            XCTFail("The provider reported ready without a negotiated microphone stream")
        } catch {
            XCTAssertEqual(error.localizedDescription, "No microphone audio was captured.")
        }
        XCTAssertEqual(fallback.phase, .error)
    }

    func testCaptureWatchdogAllowsSlowICEAndAReconnect() {
        var watchdog = VoiceCaptureWatchdog()
        let start = ContinuousClock.now
        XCTAssertEqual(watchdog.observe(connected: false, muted: false, duration: 0, packets: 0, now: start), .waiting)
        XCTAssertEqual(watchdog.observe(connected: true, muted: false, duration: 0, packets: 0, now: start + .seconds(10)), .waiting)
        XCTAssertEqual(watchdog.observe(connected: true, muted: false, duration: 1, packets: 1, now: start + .seconds(14)), .started)
        XCTAssertEqual(watchdog.observe(connected: false, muted: false, duration: 1, packets: 1, now: start + .seconds(22)), .waiting)
        XCTAssertEqual(watchdog.observe(connected: true, muted: false, duration: 1, packets: 1, now: start + .seconds(25)), .waiting)
        XCTAssertEqual(
            watchdog.observe(connected: true, muted: false, duration: 1, packets: 1, now: start + .seconds(31)),
            .failed("The microphone stopped capturing audio.")
        )
    }

    // MARK: - Helpers

    private struct ConnectedFixture {
        let session: LiveVoiceSession
        let peer: StubVoicePeerTransport
        let outbox: LiveVoiceTranscriptOutbox

        @MainActor func dispose() {
            session.dispose()
        }
    }

    private func connectedVoice(
        inputResponse: ((URLRequest) async throws -> (Int, Data))? = nil,
        transcriptResponse: @escaping (URLRequest) async throws -> (Int, Data)
    ) async throws -> ConnectedFixture {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let sessionID = UUID().uuidString
        let peer = StubVoicePeerTransport()
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, self.supportedVoiceSettings)
            }
            if request.url?.path.hasSuffix("/voice/transcript") == true {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                return try await transcriptResponse(request)
            }
            if request.url?.path.hasSuffix("/agent/input") == true, let inputResponse {
                return try await inputResponse(request)
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (200, self.emptySnapshot(sessionID: sessionID, title: "Transcript"))
            }
            if request.url?.path.hasSuffix("/events") == true {
                // Keep SSE open like a live backend stream until cancelled.
                try await Task.sleep(for: .seconds(30))
                return (200, Data())
            }
            if request.url?.path == "/v1/voice/connect" {
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            }
            return (200, Data())
        }
        let session = LiveVoiceSession(
            client: client,
            sessionID: sessionID,
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        session.start()
        try await waitUntil { session.phase == .listening }
        return ConnectedFixture(
            session: session,
            peer: peer,
            outbox: LiveVoiceTranscriptOutbox.shared(client: client, sessionID: sessionID)
        )
    }

    private func waitUntil(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for voice state")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func emptySnapshot(sessionID: String, title: String) -> Data {
        Data("""
        {"session":{"id":"\(sessionID)","title":"\(title)","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}
        """.utf8)
    }

    private var supportedVoiceSettings: Data {
        Data("""
        {"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}
        """.utf8)
    }
}
