import AVFoundation
import Observation
import UIKit
import WebKit
import XCTest
@testable import jaz

@MainActor
final class LiveVoiceNativeTests: XCTestCase {
    override func tearDown() async throws {
        StubBackendURLProtocol.handler = nil
        try await super.tearDown()
    }

    func testOrdinaryInputCarriesCallAndNativeTurnIdentity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transport)
        let session = LiveVoiceSession(client: client, sessionID: "voice-thread")
        defer {
            session.dispose()
            transport.invalidateAndCancel()
        }
        let admitted = expectation(description: "Raw reply reached ordinary input")
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/voice-thread/agent/input")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
            XCTAssertEqual(body?["message"] as? String, "Yeah")
            let context = (body?["contexts"] as? [[String: Any]])?.first
            XCTAssertEqual(context?["type"] as? String, "voice")
            XCTAssertEqual(context?["id"] as? String, "call-identity")
            XCTAssertEqual(context?["request_id"] as? String, "native-user-turn")
            XCTAssertEqual(context?["text"] as? String, "Question: Do you mean Hadrian?\nCancellation origin: turn_cleanup\nUser: Yeah")
            XCTAssertNil(body?["answers"])
            admitted.fulfill()
            return (200, Data("{}".utf8))
        }
        session.receive([
            "type": "request", "id": "bridge-request", "operation": "input",
            "body": ["message": "Yeah", "contexts": [["type": "voice", "id": "call-identity", "request_id": "native-user-turn", "text": "Question: Do you mean Hadrian?\nCancellation origin: turn_cleanup\nUser: Yeah"]]],
        ])
        await fulfillment(of: [admitted], timeout: 3)
    }

    func testConnectUsesTheNativeSessionIdentity() async throws {
        for sessionID in ["prime-thread", "other-bot-thread"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubBackendURLProtocol.self]
            let transport = URLSession(configuration: configuration)
            let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transport)
            let session = LiveVoiceSession(client: client, sessionID: sessionID)
            defer {
                session.dispose()
                transport.invalidateAndCancel()
            }
            let connected = expectation(description: "Connect reached the backend for \(sessionID)")
            StubBackendURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.path, "/v1/voice/connect")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                XCTAssertEqual(body?["session_id"] as? String, sessionID)
                XCTAssertEqual(body?["sdp"] as? String, "v=0\r\noffer")
                XCTAssertEqual(body?["context"] as? String, "Thread: Prime")
                connected.fulfill()
                return (201, Data("{}".utf8))
            }
            var payload = ["sdp": "v=0\r\noffer", "context": "Thread: Prime"]
            if sessionID == "other-bot-thread" {
                payload["session_id"] = "other-thread"
            }
            session.receive([
                "type": "request", "id": UUID().uuidString, "operation": "connect",
                "body": payload,
            ])
            await fulfillment(of: [connected], timeout: 3)
        }
    }

    func testMicrophoneLevelIsSeparateFromPlaybackAndClearsWhenTheCallFails() {
        let session = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: ""), sessionID: UUID().uuidString)
        session.receive(["type": "level", "value": 0.8, "microphone": 0.2])
        XCTAssertEqual(session.level, 0.8)
        XCTAssertEqual(session.microphoneLevel, 0.2)
        session.fail("Voice disconnected.")
        XCTAssertEqual(session.microphoneLevel, 0)
        session.dispose()
    }

    func testEndingBeforeTransportStartsCompletesImmediately() {
        let session = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: ""), sessionID: UUID().uuidString)
        session.receive(["type": "state", "value": ["phase": "connecting"]])
        session.end()
        XCTAssertEqual(session.phase, .off)
        session.dispose()
    }

    func testDesktopRelayAvailabilityAndProviderSettingsRecoveryBeforeCapture() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: transport)
        let session = LiveVoiceSession(client: client, sessionID: "unsupported-voice")
        defer {
            session.dispose()
            transport.invalidateAndCancel()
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
        for _ in 0..<100 where session.phase == .connecting {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.phase, .error)
        XCTAssertEqual(session.error, "Connect your Jaz desktop app to use Claude voice.")
        XCTAssertEqual(paths, ["/v1/settings/voice", "/v1/voice/claude/status"], "An unavailable relay must stop before microphone capture or signaling")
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

    func testBundledWebViewIsSecureAndCanCreateAnActualWebRTCOffer() async throws {
        let session = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: ""), sessionID: UUID().uuidString)
        let webView = session.makeWebView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(webView)
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.makeKeyAndVisible()
        defer {
            session.dispose()
            webView.removeFromSuperview()
            window.isHidden = true
        }
        try await waitForDocument(webView)
        let value = try await webView.callAsyncJavaScript(
            """
            const peer = new RTCPeerConnection()
            peer.addTransceiver('audio', { direction: 'sendrecv' })
            peer.createDataChannel('oai-events')
            const offer = await peer.createOffer()
            peer.close()
            return {
                secure: isSecureContext,
                microphoneAPI: typeof navigator.mediaDevices.getUserMedia,
                audio: offer.sdp.includes('m=audio'),
                data: offer.sdp.includes('m=application'),
                bridge: typeof window.jazVoice.command
            }
            """,
            contentWorld: .page
        ) as? [String: Any]
        XCTAssertEqual(value?["secure"] as? Bool, true)
        XCTAssertEqual(value?["microphoneAPI"] as? String, "function")
        XCTAssertEqual(value?["audio"] as? Bool, true)
        XCTAssertEqual(value?["data"] as? Bool, true)
        XCTAssertEqual(value?["bridge"] as? String, "function")
        XCTAssertEqual(session.phase, .off)
        _ = try await webView.evaluateJavaScript("window.webkit.messageHandlers.liveVoice.postMessage({type: 'state', value: {phase: 'listening'}})\nnull")
        for _ in 0..<20 where session.phase != .listening {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.phase, .listening, "Only the trusted bundled main frame should reach the native bridge")
        // Native state can lag behind a closed JavaScript session. The native
        // send result must tell the UI to retain its draft in that interval.
        session.receive(["type": "state", "value": ["phase": "listening"]])
        let accepted = await session.sendText("Keep this unsent draft")
        XCTAssertFalse(accepted)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertTrue(session.error.contains("wasn’t sent"))
        _ = try await webView.evaluateJavaScript("window.jazVoice.command = () => true\nnull")
        let retried = await session.sendText("Keep this unsent draft")
        XCTAssertTrue(retried)
        XCTAssertTrue(session.error.isEmpty)
        session.receive(["type": "state", "value": ["phase": "listening", "error": "Agent updates are reconnecting"]])
        let acceptedWithOtherError = await session.sendText("Another message")
        XCTAssertTrue(acceptedWithOtherError)
        XCTAssertEqual(session.error, "Agent updates are reconnecting")
    }

    func testRealMicrophoneCaptureReachesNativeSignalingAndCleansUpRejectedCall() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant simulator microphone access to jazresearch.jaz to run the capture probe.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let session = LiveVoiceSession(client: client, sessionID: "capture-probe")
        let webView = session.makeWebView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(webView)
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.makeKeyAndVisible()
        defer {
            session.dispose()
            webView.removeFromSuperview()
            window.isHidden = true
        }
        try await waitForDocument(webView)
        _ = try await webView.evaluateJavaScript("""
        window.OriginalPeer = RTCPeerConnection
        window.RTCPeerConnection = class extends OriginalPeer {
            addTrack(track, stream) {
                window.capturedTrack = track
                return super.addTrack(track, stream)
            }
        }
        null
        """)
        var signaled = false
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, self.supportedVoiceSettings)
            }
            if request.url?.path == "/v1/voice/connect" {
                signaled = true
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
                XCTAssertNil(body?["model"], "The backend owns the provider model")
                let offer = try XCTUnwrap(body?["sdp"] as? String)
                XCTAssertTrue(offer.contains("m=audio"))
                XCTAssertTrue(offer.contains("m=application"))
                let track = try await webView.evaluateJavaScript("window.capturedTrack.readyState") as? String
                XCTAssertEqual(track, "live", "The real microphone must be live before signaling")
                return (503, Data("{\"error\":\"Fixture rejected the live call\"}".utf8))
            }
            if request.url?.path.hasSuffix("/messages") == true {
                let snapshot: [String: Any] = [
                    "session": ["id": "capture-probe", "title": "Capture probe", "status": "idle"],
                    "messages": [], "events": [], "latest_event_seq": 0,
                ]
                return (200, try JSONSerialization.data(withJSONObject: snapshot))
            }
            return (204, Data())
        }
        session.start()
        for _ in 0..<150 where session.phase == .connecting {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(signaled, "Actual microphone capture must produce the SDP sent to the native client")
        XCTAssertEqual(session.phase, .error)
        XCTAssertEqual(session.error, "Fixture rejected the live call")
        let ended = try await webView.evaluateJavaScript("window.capturedTrack.readyState") as? String
        XCTAssertEqual(ended, "ended", "Rejected signaling must release the real microphone")
    }

    func testDisposingReleasesWebViewAndMessageHandler() async throws {
        var session: LiveVoiceSession? = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: ""), sessionID: UUID().uuidString)
        weak var releasedView = session?.makeWebView()
        session?.dispose()
        session = nil
        for _ in 0..<30 where releasedView != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(releasedView)
    }

    func testTransportTerminationStopsNativeEventReconnects() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let session = LiveVoiceSession(client: client, sessionID: UUID().uuidString)
        defer { session.dispose() }
        let subscribed = expectation(description: "Native event subscription opened")
        var reads = 0
        StubBackendURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/events") == true)
            reads += 1
            if reads == 1 {
                subscribed.fulfill()
            }
            return (200, Data())
        }
        session.receive(["type": "subscribe", "id": "terminated-webview", "after": 0])
        await fulfillment(of: [subscribed], timeout: 2)
        session.transportTerminated()
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertEqual(session.phase, .error)
        XCTAssertEqual(reads, 1, "A dead WebKit document cannot unsubscribe its native stream; native failure must stop reconnecting")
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


    func testBundledTranscriptStopsAutomaticRetryAfterPermanentRejection() async throws {
        var writes = 0
        let fixture = try await scriptedVoice { _ in
            writes += 1
            return (401, Data("{\"error\":\"Pairing expired\"}".utf8))
        }
        defer {
            fixture.session.dispose()
            fixture.webView.removeFromSuperview()
            fixture.window.isHidden = true
        }
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "turn.done",
            "turn": ["role": "user", "transcript": "Keep this rejected transcript"],
        ])
        try await Task.sleep(for: .milliseconds(1350))
        XCTAssertEqual(writes, 1, "The integrated JS/native path must respect native permanent-failure policy")
        XCTAssertTrue(fixture.session.error.contains("Pairing expired"))
        fixture.session.receive(["type": "state", "value": ["phase": "listening", "error": ""]])
        XCTAssertTrue(fixture.session.error.contains("Pairing expired"), "A transport update cannot clear an unsaved transcript error")
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "turn.done",
            "turn": ["role": "user", "transcript": "Keep later rejected speech too"],
        ])
        fixture.session.dispose()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(writes, 1, "New speech and closing must not override a permanent rejection")
    }

    func testSettingsFailureSurvivesOrdinaryTransportState() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let session = LiveVoiceSession(client: client, sessionID: UUID().uuidString)
        defer { session.dispose() }
        StubBackendURLProtocol.handler = { _ in
            (503, Data("{\"error\":\"Voices unavailable\"}".utf8))
        }
        await session.loadSettings()
        session.receive(["type": "state", "value": ["phase": "listening", "error": ""]])
        XCTAssertEqual(session.settingsError, "Voices unavailable")
        XCTAssertFalse(session.settingsBusy)
        XCTAssertTrue(session.error.isEmpty)
        XCTAssertNil(session.settings)
        session.receive(["type": "state", "value": ["phase": "listening", "error": "Agent updates disconnected"]])
        StubBackendURLProtocol.handler = { _ in
            (200, Data("{\"agent\":\"openai\",\"provider\":\"openai\",\"voice\":\"cedar\",\"voices\":[\"cedar\"],\"providers\":[]}".utf8))
        }
        await session.loadSettings()
        XCTAssertEqual(session.settings?.voice, "cedar")
        XCTAssertTrue(session.settingsError.isEmpty)
        XCTAssertFalse(session.settingsBusy)
        XCTAssertEqual(session.error, "Agent updates disconnected")
    }


    func testBundledTranscriptDebouncesDeltasAndFlushesFinalAndClose() async throws {
        var writes: [[LiveVoiceMessage]] = []
        let partialSaved = expectation(description: "coalesced partial saved")
        let finalSaved = expectation(description: "final saved immediately")
        let closeSaved = expectation(description: "last partial saved on close")
        let expected = [partialSaved, finalSaved, closeSaved]
        let fixture = try await scriptedVoice { request in
            writes.append(try JSONDecoder().decode([LiveVoiceMessage].self, from: request.bodyData()))
            if writes.count <= expected.count {
                expected[writes.count - 1].fulfill()
            }
            return (204, Data())
        }
        defer {
            fixture.session.dispose()
            fixture.webView.removeFromSuperview()
            fixture.window.isHidden = true
        }
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "input_transcript.added", "item": ["text": "Keep"],
        ])
        try await Task.sleep(for: .milliseconds(100))
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "input_transcript.added", "item": ["text": " these words"],
        ])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(writes.isEmpty, "A delta should be journaled immediately and coalesced before HTTP")
        await fulfillment(of: [partialSaved], timeout: 2)
        XCTAssertEqual(writes.first?.first?.text, "Keep these words")
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "turn.done", "turn": ["role": "user", "transcript": "Keep these final words."],
        ])
        await fulfillment(of: [finalSaved], timeout: 0.2)
        XCTAssertEqual(writes.last?.first?.text, "Keep these final words.")
        XCTAssertEqual(writes.first?.first?.id, writes.last?.first?.id)
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "input_transcript.added", "item": ["text": "One last partial"],
        ])
        _ = try await fixture.webView.callAsyncJavaScript(
            "window.jazVoice.command('end')\nreturn null",
            contentWorld: .page
        )
        await fulfillment(of: [closeSaved], timeout: 0.2)
        XCTAssertEqual(writes.last?.first?.text, "One last partial")
        XCTAssertEqual(writes.count, 3)
    }

    func testSharedBundleCaptureWaveIgnoresAgentPlayback() async throws {
        let fixture = try await scriptedVoice { _ in (204, Data()) }
        defer {
            fixture.session.dispose()
            fixture.webView.removeFromSuperview()
            fixture.window.isHidden = true
        }
        _ = try await fixture.webView.evaluateJavaScript("window.scriptedPeer.ontrack({ track: { kind: 'audio' } })")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertGreaterThan(fixture.session.level, 0)
        XCTAssertEqual(fixture.session.microphoneLevel, 0)
        _ = try await fixture.webView.evaluateJavaScript("window.scriptedMicrophone.loudness = 0.1")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertGreaterThan(fixture.session.microphoneLevel, 0)
        XCTAssertLessThan(fixture.session.microphoneLevel, fixture.session.level)
    }

    func testSharedBundleTypedInputUsesNativeTranscriptOutboxAndAgentInput() async throws {
        let saved = expectation(description: "Typed transcript persisted by native outbox")
        let admitted = expectation(description: "Typed text reached agent input")
        var message: LiveVoiceMessage?
        var context: [String: Any]?
        let fixture = try await scriptedVoice(inputResponse: { request in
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
        defer {
            fixture.session.dispose()
            fixture.webView.removeFromSuperview()
            fixture.window.isHidden = true
        }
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
        let fixture = try await scriptedVoice { _ in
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
        try await emitVoiceEvent(fixture.webView, event: [
            "type": "turn.done", "turn": ["role": "user", "transcript": "Preserve this on dismissal"],
        ])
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
        fixture.webView.removeFromSuperview()
        fixture.window.isHidden = true
        await fulfillment(of: [saved, recovered], timeout: 3)
        XCTAssertEqual(writes, 2)
        XCTAssertTrue(fixture.session.error.isEmpty)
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

    private func scriptedVoice(
        startNatively: Bool = false,
        inputResponse: ((URLRequest) async throws -> (Int, Data))? = nil,
        transcriptResponse: @escaping (URLRequest) async throws -> (Int, Data)
    ) async throws -> (session: LiveVoiceSession, webView: WKWebView, window: UIWindow) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let sessionID = UUID().uuidString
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
                let snapshot: [String: Any] = [
                    "session": ["id": sessionID, "title": "Transcript", "status": "idle"],
                    "messages": NSNull(), "events": [], "latest_event_seq": 0,
                ]
                return (200, try JSONSerialization.data(withJSONObject: snapshot))
            }
            if request.url?.path == "/v1/voice/connect" {
                return (201, Data("{\"provider\":\"openai\",\"sdp\":\"v=0\\r\\nanswer\"}".utf8))
            }
            return (200, Data())
        }
        let session = LiveVoiceSession(client: client, sessionID: sessionID)
        let webView = session.makeWebView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(webView)
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.makeKeyAndVisible()
        try await waitForDocument(webView)
        _ = try await webView.callAsyncJavaScript(
            """
            const track = { enabled: true, stop() {} }
            window.scriptedMicrophone = {
                loudness: 0,
                getTracks: () => [track],
                getAudioTracks: () => [track]
            }
            navigator.mediaDevices.getUserMedia = async () => window.scriptedMicrophone
            window.MediaStream = class {
                loudness = 0.2
            }
            window.Audio = class extends EventTarget {
                play() {
                    return Promise.resolve()
                }
                pause() {}
            }
            window.AudioContext = class {
                createAnalyser() {
                    return {
                        sources: [],
                        getByteTimeDomainData(array) {
                            const loudness = this.sources.reduce((sum, stream) => sum + stream.loudness, 0)
                            array.fill(128 + Math.round(loudness * 127))
                        }
                    }
                }
                createMediaStreamSource(stream) {
                    return { connect: (analyser) => analyser.sources.push(stream) }
                }
                resume() {
                    return Promise.resolve()
                }
                close() {
                    return Promise.resolve()
                }
            }
            window.scriptedChannel = {
                readyState: 'open',
                send(data) {
                    if (JSON.parse(data).type === 'session.close') {
                        queueMicrotask(() => this.onmessage({ data: '{"type":"session.closed"}' }))
                    }
                },
                close() {
                    this.readyState = 'closed'
                }
            }
            window.RTCPeerConnection = class {
                iceGatheringState = 'complete'
                constructor() {
                    window.scriptedPeer = this
                }
                createDataChannel() {
                    return window.scriptedChannel
                }
                addTrack() {}
                createOffer() {
                    return Promise.resolve({ type: 'offer', sdp: 'offer' })
                }
                async setLocalDescription(offer) {
                    this.localDescription = offer
                }
                async setRemoteDescription() {
                    queueMicrotask(() => window.scriptedChannel.onmessage({ data: '{"type":"session.started"}' }))
                }
                close() {}
            }
            if (!startNatively) {
                window.jazVoice.command('start', sessionID, { provider: 'openai' })
            }
            return null
            """,
            arguments: ["sessionID": sessionID, "startNatively": startNatively],
            contentWorld: .page
        )
        if startNatively {
            session.start()
        }
        for _ in 0..<50 where session.phase != .listening {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.phase, .listening)
        return (session, webView, window)
    }

    private func emitVoiceEvent(_ webView: WKWebView, event: [String: Any]) async throws {
        _ = try await webView.callAsyncJavaScript(
            "window.scriptedChannel.onmessage({ data: JSON.stringify(event) })\nreturn null",
            arguments: ["event": event],
            contentWorld: .page
        )
    }



    func testNativeAudioInterruptionDoesNotEndWebKitOwnedCall() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw XCTSkip("Grant simulator microphone access to run native voice startup.")
        }
        let fixture = try await scriptedVoice(startNatively: true) { _ in
            (204, Data())
        }
        defer {
            fixture.session.dispose()
            fixture.webView.removeFromSuperview()
            fixture.window.isHidden = true
        }
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
                AVAudioSessionInterruptionReasonKey: AVAudioSession.InterruptionReason.default.rawValue,
            ]
        )
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fixture.session.phase, .listening, "The native audio session does not own WebKit's call and cannot terminate it")
        fixture.session.end()
        for _ in 0..<20 where fixture.session.phase == .ending {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(fixture.session.phase, .off, "An explicit end action must still close the WebKit call")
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
        let client = APIClient(baseURL: "https://voice.invalid", token: "fixture", session: URLSession(configuration: configuration))
        let session = LiveVoiceSession(client: client, sessionID: "connected-media")
        let webView = session.makeWebView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(webView)
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.makeKeyAndVisible()
        defer {
            session.dispose()
            webView.removeFromSuperview()
            window.isHidden = true
        }
        try await waitForDocument(webView)
        _ = try await webView.evaluateJavaScript("""
        window.fixtureCommands = []
        window.OriginalPeer = RTCPeerConnection
        window.RTCPeerConnection = class extends OriginalPeer {
            constructor() {
                super()
                window.fixtureClient = this
            }
        }
        window.OriginalAudio = Audio
        window.Audio = function(...args) {
            const audio = new window.OriginalAudio(...args)
            window.fixturePlaybackAudio = audio
            return audio
        }
        const originalCommand = window.jazVoice.command
        window.jazVoice.command = function(command, value) {
            window.fixtureCommands.push(command)
            return originalCommand(command, value)
        }
        null
        """)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, self.supportedVoiceSettings)
            }
            if request.url?.path == "/v1/voice/connect" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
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
                let snapshot: [String: Any] = [
                    "session": ["id": "connected-media", "title": "Connected media", "status": "idle"],
                    "messages": [], "events": [], "latest_event_seq": 0,
                ]
                return (200, try JSONSerialization.data(withJSONObject: snapshot))
            }
            return (200, Data())
        }
        session.start()
        for _ in 0..<400 where session.phase == .connecting {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.phase, .listening, session.error)
        try await Task.sleep(for: .milliseconds(1500))
        let diagnostics = try await webView.callAsyncJavaScript(
            """
            const stats = await window.fixtureClient.getStats()
            window.fixtureCapturedTracks = window.fixtureClient.getSenders().map(sender => sender.track).filter(track => track?.kind === 'audio')
            return {
                state: window.fixtureClient.connectionState,
                commands: window.fixtureCommands,
                inbound: [...stats.values()].filter(item => item.type === 'inbound-rtp' && item.kind === 'audio').reduce((sum, item) => sum + (item.packetsReceived ?? 0), 0),
                outbound: [...stats.values()].filter(item => item.type === 'outbound-rtp' && item.kind === 'audio').reduce((sum, item) => sum + (item.packetsSent ?? 0), 0)
            }
            """,
            contentWorld: .page
        ) as? [String: Any]
        XCTAssertEqual(session.phase, .listening, session.error)
        XCTAssertEqual(diagnostics?["state"] as? String, "connected")
        XCTAssertEqual(diagnostics?["commands"] as? [String], ["start"], "No automatic native end command should be issued")
        XCTAssertGreaterThan(diagnostics?["inbound"] as? Int ?? 0, 0, "Actual remote audio must reach the WebRTC client")
        XCTAssertGreaterThan(diagnostics?["outbound"] as? Int ?? 0, 0, "Actual captured microphone audio must reach the fixture")
        print("CONNECTED_VOICE_MEDIA \(diagnostics ?? [:])")
        session.toggleMute()
        for _ in 0..<50 where !session.muted {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.muted)
        let mutedTracks = try await webView.evaluateJavaScript("window.fixtureClient.getSenders().filter(sender => sender.track?.kind === 'audio').map(sender => sender.track.enabled)") as? [Bool]
        XCTAssertEqual(mutedTracks, [false], "The microphone control must disable the actual outgoing audio track")
        session.toggleMute()
        for _ in 0..<50 where session.muted {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(session.muted)
        let unmutedTracks = try await webView.evaluateJavaScript("window.fixtureClient.getSenders().filter(sender => sender.track?.kind === 'audio').map(sender => sender.track.enabled)") as? [Bool]
        XCTAssertEqual(unmutedTracks, [true])
        session.toggleSpeaker()
        for _ in 0..<50 where !session.speakerMuted {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.speakerMuted)
        let playbackMuted = try await webView.evaluateJavaScript("window.fixturePlaybackAudio.muted") as? Bool
        XCTAssertEqual(playbackMuted, true, "The speaker control must mute the actual remote audio element")
        session.toggleSpeaker()
        for _ in 0..<50 where session.speakerMuted {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(session.speakerMuted)
        let playbackUnmuted = try await webView.evaluateJavaScript("window.fixturePlaybackAudio.muted") as? Bool
        XCTAssertEqual(playbackUnmuted, false)
        await webView.setMicrophoneCaptureState(.muted)
        XCTAssertEqual(webView.microphoneCaptureState, .muted)
        XCTAssertEqual(session.phase, .listening, "A WebKit capture-state request must preserve the conversation")
        await webView.setMicrophoneCaptureState(.active)
        XCTAssertEqual(webView.microphoneCaptureState, .active)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(session.phase, .listening, "A WebKit capture-state request must not reconnect voice")
        let resumed = try await webView.evaluateJavaScript("window.fixtureClient.connectionState") as? String
        XCTAssertEqual(resumed, "connected")
        session.end()
        for _ in 0..<100 where session.phase == .ending {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.phase, .off)
        let capturedTrackStates = try await webView.evaluateJavaScript("window.fixtureCapturedTracks.map(track => track.readyState)") as? [String]
        XCTAssertEqual(capturedTrackStates, ["ended"], "End must stop the captured microphone track even after the peer clears its sender list")
    }

    private func waitForDocument(_ webView: WKWebView) async throws {
        for _ in 0..<100 {
            if let ready = try? await webView.evaluateJavaScript("Boolean(window.jazVoice)") as? Bool, ready {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Bundled voice JavaScript did not load")
        throw URLError(.timedOut)
    }

    private var supportedVoiceSettings: Data {
        Data("""
        {"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}
        """.utf8)
    }
}
