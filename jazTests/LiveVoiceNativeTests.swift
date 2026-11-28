import ActivityKit
import AVFoundation
import Observation
import XCTest
@testable import jaz

@MainActor
final class LiveVoiceNativeTests: XCTestCase {
    override func tearDown() async throws {
        StubBackendURLProtocol.handler = nil
        TalkToJazIntent.handler = nil
        try await super.tearDown()
    }

    func testNativeWebRTCTransportProducesRealAudioAndDataSDPWithoutWebView() async throws {
        let transport = NativeWebRTCTransport()
        defer { transport.close() }
        let sdp = try await transport.createOffer(withDataChannel: true)
        XCTAssertTrue(sdp.hasPrefix("v=0"))
        XCTAssertTrue(sdp.contains("m=audio"), "Offer must include an audio media section")
        XCTAssertTrue(sdp.contains("m=application"), "OpenAI offer must include the oai-events data channel")
    }

    func testConnectRunsSettingsAndSnapshotInParallelAndSendsNativeSessionIdentity() async throws {
        for sessionID in ["prime-thread", "other-bot-thread"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubBackendURLProtocol.self]
            let transportSession = URLSession(configuration: configuration)
            let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
            let peer = StubVoicePeerTransport()
            let session = LiveVoiceSession(
                client: client,
                sessionID: sessionID,
                makeTransport: { peer },
                requestRecordPermission: { true }
            )
            defer {
                session.dispose()
                transportSession.invalidateAndCancel()
            }
            let connected = expectation(description: "Connect reached backend for \(sessionID)")
            StubBackendURLProtocol.handler = { request in
                switch request.url?.path {
                case "/v1/settings/voice":
                    return (200, self.supportedVoiceSettings)
                case "/v1/sessions/\(sessionID)/messages":
                    XCTAssertEqual(request.url?.query, "turns=14")
                    return (200, self.emptySnapshot(sessionID: sessionID, title: "Prime"))
                case "/v1/voice/connect":
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                    let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                    XCTAssertEqual(body?["session_id"] as? String, sessionID)
                    XCTAssertNil(body?["model"], "The backend owns the provider model")
                    XCTAssertTrue((body?["sdp"] as? String)?.hasPrefix("v=0") == true)
                    XCTAssertTrue((body?["context"] as? String)?.contains("Thread: Prime") == true)
                    connected.fulfill()
                    return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
                default:
                    return (200, Data())
                }
            }
            session.start()
            await fulfillment(of: [connected], timeout: 3)
            try await waitUntil { session.phase == .listening }
            XCTAssertEqual(peer.createOfferCalls, [true])
        }
    }

    func testMicrophoneLevelIsSeparateFromPlaybackAndClearsOnFailure() async throws {
        let fixture = try await connectedVoice { _ in (204, Data()) }
        defer { fixture.dispose() }
        fixture.peer.emitLevels(level: 0.8, microphone: 0.0)
        XCTAssertEqual(fixture.session.level, 0.8)
        XCTAssertEqual(fixture.session.microphoneLevel, 0.0)
        fixture.peer.emitLevels(level: 0.8, microphone: 0.2)
        XCTAssertEqual(fixture.session.microphoneLevel, 0.2)
        fixture.session.fail("Voice disconnected.")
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
        defer {
            session.dispose()
            transportSession.invalidateAndCancel()
        }
        var paths: [String] = []
        var selectedProvider = "claude"
        var desktopAvailable = false
        var rejectAdditionalReads = false
        StubBackendURLProtocol.handler = { request in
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
            XCTAssertEqual(request.url?.path, "/v1/sessions/thread/voice/transcript")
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

    func testTranscriptDebouncesDeltasFlushesFinalAndCloseAndStopsAfterPermanentRejection() async throws {
        var writes: [[LiveVoiceMessage]] = []
        let partialSaved = expectation(description: "coalesced partial saved")
        let finalSaved = expectation(description: "final saved immediately")
        let closeSaved = expectation(description: "last partial saved on close")
        let expected = [partialSaved, finalSaved, closeSaved]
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
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(writes.isEmpty, "A delta should be coalesced before HTTP")
        await fulfillment(of: [partialSaved], timeout: 2)
        XCTAssertEqual(writes.first?.first?.text, "Keep these words")

        try fixture.peer.emitEvent(["type": "turn.done", "turn": ["role": "user", "transcript": "Keep these final words."]])
        await fulfillment(of: [finalSaved], timeout: 0.5)
        XCTAssertEqual(writes.last?.first?.text, "Keep these final words.")
        XCTAssertEqual(writes.first?.first?.id, writes.last?.first?.id)

        try fixture.peer.emitEvent(["type": "input_transcript.added", "item": ["text": "One last partial"]])
        fixture.session.end()
        await fulfillment(of: [closeSaved], timeout: 0.5)
        XCTAssertEqual(writes.last?.first?.text, "One last partial")
        XCTAssertEqual(writes.count, 3)
    }

    func testTypedInputUsesNativeTranscriptOutboxAndAgentInput() async throws {
        let saved = expectation(description: "Typed transcript persisted by native outbox")
        let admitted = expectation(description: "Typed text reached agent input")
        var message: LiveVoiceMessage?
        var context: [String: Any]?
        let fixture = try await connectedVoice(inputResponse: { request in
            let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
            XCTAssertEqual(body?["message"] as? String, "Include these typed words.")
            context = (body?["contexts"] as? [[String: Any]])?.first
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
        fixture.transportSession.invalidateAndCancel()
    }

    func testSettingsFailureSurvivesOrdinaryTransportState() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let session = LiveVoiceSession(client: client, sessionID: UUID().uuidString, makeTransport: { StubVoicePeerTransport() })
        defer {
            session.dispose()
            transportSession.invalidateAndCancel()
        }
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

    // MARK: - Background Talk to Jaz (LiveVoiceStore + LiveActivityIntent)

    func testBackgroundTalkToJazStartsInDynamicIslandWithoutOpeningApp() async throws {
        let env = try await makeBackgroundVoiceEnvironment(appActive: false)
        defer { env.tearDown() }

        var foregroundCalls = 0
        try await env.store.startPrimaryBot {
            foregroundCalls += 1
        }

        XCTAssertEqual(foregroundCalls, 0, "Talk to Jaz must not open Jaz when background capture succeeds")
        XCTAssertNil(env.navigation.primaryVoice, "No full-screen voice UI should open while running in the Dynamic Island")
        XCTAssertEqual(env.peers.count, 1)
        XCTAssertEqual(env.peers[0].prepareCalls, 1, "Audio session must be claimed synchronously before network work")
        XCTAssertEqual(env.store.activeCall?.voice.phase, .listening)
        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            $0.attributes.conversationID == "primary" && $0.activityState == .active
        })
        XCTAssertEqual(activity.attributes.title, "Prime")

        // Tapping the Dynamic Island reveals the same live call without starting a second transport.
        let url = try XCTUnwrap(activity.attributes.url)
        XCTAssertTrue(env.store.open(url))
        XCTAssertEqual(env.navigation.primaryVoice?.botID, "primary")
        XCTAssertEqual(env.peers.count, 1)

        // Ending from the Dynamic Island cleans up the call.
        _ = try await ControlJazVoiceIntent(activityID: activity.id, command: .end).perform()
        try await waitUntil { env.store.activeCall == nil }
        XCTAssertTrue(env.peers[0].closed)
    }

    func testBackgroundAudioRefusalOpensJazAndRetriesInForeground() async throws {
        let env = try await makeBackgroundVoiceEnvironment(appActive: false)
        defer { env.tearDown() }
        let refused = StubVoicePeerTransport()
        refused.prepareError = LiveVoiceError("The microphone could not open: Session activation failed")
        env.queuedPeers = [refused, StubVoicePeerTransport()]

        var opened = 0
        try await env.store.startPrimaryBot {
            opened += 1
            env.isAppActive = true
        }

        XCTAssertEqual(opened, 1, "A background audio refusal should foreground Jaz and retry")
        XCTAssertEqual(env.peers.count, 2)
        XCTAssertEqual(env.store.activeCall?.voice.phase, .listening)
        XCTAssertEqual(env.navigation.primaryVoice?.botID, "primary")
        XCTAssertEqual(
            env.store.error,
            "Jaz opened because voice could not start in the background. The microphone could not open: Session activation failed"
        )
    }

    func testRealMicrophoneAndRemoteAudioStayConnectedUntilExplicitEnd() async throws {
        guard let peerAddress = ProcessInfo.processInfo.environment["JAZ_VOICE_TEST_PEER_URL"],
              let peerURL = URL(string: peerAddress) else {
            throw XCTSkip("Set JAZ_VOICE_TEST_PEER_URL to a local WebRTC fixture's offer endpoint for the connected-media probe.")
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant microphone access to run the connected-media probe.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transportSession)
        let session = LiveVoiceSession(client: client, sessionID: "connected-media")
        defer {
            session.dispose()
            transportSession.invalidateAndCancel()
        }
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, self.supportedVoiceSettings)
            }
            if request.url?.path == "/v1/voice/connect" {
                let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                let offer = try XCTUnwrap(body?["sdp"] as? String)
                var fixtureRequest = URLRequest(url: peerURL)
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
        session.start()
        try await waitUntil(timeout: .seconds(15)) { session.phase != .connecting }
        XCTAssertEqual(session.phase, .listening, session.error)
        session.toggleMute()
        XCTAssertTrue(session.muted)
        session.toggleMute()
        XCTAssertFalse(session.muted)
        session.toggleSpeaker()
        XCTAssertTrue(session.speakerMuted)
        session.toggleSpeaker()
        XCTAssertFalse(session.speakerMuted)
        session.end()
        try await waitUntil { session.phase == .off }
    }

    // MARK: - Helpers

    private struct ConnectedFixture {
        let session: LiveVoiceSession
        let peer: StubVoicePeerTransport
        let transportSession: URLSession

        @MainActor func dispose() {
            session.dispose()
            transportSession.invalidateAndCancel()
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
        return ConnectedFixture(session: session, peer: peer, transportSession: transportSession)
    }

    @MainActor
    private final class BackgroundVoiceEnv {
        let defaults: UserDefaults
        let suiteName: String
        let transportSession: URLSession
        let connection: ConnectionStore
        let navigation: NavigationStore
        let sessions: SessionStore
        let system: SystemIntegrationStore
        var store: LiveVoiceStore!
        var isAppActive: Bool
        var queuedPeers: [StubVoicePeerTransport] = []
        var peers: [StubVoicePeerTransport] = []

        init(
            defaults: UserDefaults,
            suiteName: String,
            transportSession: URLSession,
            connection: ConnectionStore,
            navigation: NavigationStore,
            sessions: SessionStore,
            system: SystemIntegrationStore,
            appActive: Bool
        ) {
            self.defaults = defaults
            self.suiteName = suiteName
            self.transportSession = transportSession
            self.connection = connection
            self.navigation = navigation
            self.sessions = sessions
            self.system = system
            self.isAppActive = appActive
            let listeners = IdleTimerGuard { _ in }
            self.store = LiveVoiceStore(
                connection: connection,
                navigation: navigation,
                sessions: sessions,
                system: system,
                listeners: listeners,
                makeTransport: { [unowned self] in
                    let peer = queuedPeers.isEmpty ? StubVoicePeerTransport() : queuedPeers.removeFirst()
                    peers.append(peer)
                    return peer
                },
                requestRecordPermission: { true },
                microphoneUndecided: { false },
                appActive: { [unowned self] in self.isAppActive },
                cleanStaleActivities: false
            )
        }

        func tearDown() {
            store.endActiveCall()
            system.notificationsEnabled = false
            system.reset()
            connection.signOut()
            transportSession.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeBackgroundVoiceEnvironment(appActive: Bool) async throws -> BackgroundVoiceEnv {
        let suiteName = "LiveVoiceBackgroundTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = BackendSettings(defaults: defaults)
        let url = "https://\(UUID().uuidString.lowercased()).voice.invalid"
        settings.setToken("fixture", for: url)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transportSession = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Data(#"{"bots":[{"id":"primary","name":"Prime","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"}]}"#.utf8))
            case "/v1/settings/voice":
                return (200, self.supportedVoiceSettings)
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/sessions/primary/messages":
                return (200, self.emptySnapshot(sessionID: "primary", title: "Prime"))
            case "/v1/sessions/primary/events":
                return (200, Data())
            default:
                return (204, Data())
            }
        }
        let connection = ConnectionStore(settings: settings, session: transportSession)
        let error = await connection.connect(rawURL: url)
        XCTAssertNil(error)
        let navigation = NavigationStore(defaults: defaults)
        let preferences = AppPreferences(defaults: defaults)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let bots = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
        await bots.refresh()
        let system = SystemIntegrationStore(
            connection: connection, navigation: navigation, sessions: sessions,
            bots: bots, preferences: preferences, defaults: defaults
        )
        return BackgroundVoiceEnv(
            defaults: defaults,
            suiteName: suiteName,
            transportSession: transportSession,
            connection: connection,
            navigation: navigation,
            sessions: sessions,
            system: system,
            appActive: appActive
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
