import AVFoundation
import Observation
import SwiftUI
import WebKit

@MainActor
@Observable
final class LiveVoiceSession {
    enum Phase: String {
        case off, connecting, listening, ending, error
    }

    private(set) var phase: Phase = .off
    private(set) var muted = false
    private(set) var speakerMuted = false
    private(set) var working = false
    private var connectionError = ""
    private(set) var inputLevel: Double = 0
    private(set) var outputLevel: Double = 0
    private(set) var inputActive = false
    private(set) var outputActive = false
    private(set) var finalizedTranscripts: Set<String> = []
    private(set) var messages: [LiveVoiceMessage] = []
    private(set) var settings: LiveVoiceSettings?
    private(set) var settingsError = ""
    private(set) var settingsBusy = false

    var error: String {
        [connectionError, outbox.error].filter { !$0.isEmpty }.joined(separator: " ")
    }

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let sessionID: String
    @ObservationIgnored private let outbox: LiveVoiceTranscriptOutbox
    @ObservationIgnored private var bridge: LiveVoiceWebBridge?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var subscriptions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var wantsStart = false
    @ObservationIgnored private var transportStarted = false
    @ObservationIgnored let activity = VoiceActivityController()

    init(client: APIClient, sessionID: String) {
        self.client = client
        self.sessionID = sessionID
        outbox = LiveVoiceTranscriptOutbox.shared(client: client, sessionID: sessionID)
    }

    func start() {
        guard !disposed, phase != .connecting, phase != .listening else { return }
        connectionError = ""
        phase = .connecting
        updateActivity()
        muted = false
        speakerMuted = false
        wantsStart = false
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let permitted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, !disposed else { return }
            guard permitted else {
                fail("Allow Jaz to use the microphone in iPhone Settings, then try again.")
                return
            }
            // WebKit owns capture, playback and audio interruptions. Activating a
            // second native audio session competes with its WebRTC session on iOS.
            wantsStart = true
            Task { [outbox] in
                try? await outbox.flush()
            }
            startIfReady()
        }
    }

    func end() {
        guard phase == .connecting || phase == .listening else { return }
        wantsStart = false
        startTask?.cancel()
        phase = .ending
        activity.end()
        outbox.flushPending()
        muted = true
        if transportStarted {
            bridge?.command("end")
        } else {
            phase = .off
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        activity.end()
        wantsStart = false
        startTask?.cancel()
        bridge?.command("dispose")
        cancelRequests()
        cancelSubscriptions()
        phase = .off
        resetLevels()
        working = false
        // Accepted transcripts remain owned by the outbox after this screen closes.
        outbox.flushPending()
    }

    func toggleMute() {
        guard phase == .listening else { return }
        bridge?.command("mute")
    }

    func toggleSpeaker() {
        guard phase == .listening else { return }
        bridge?.command("speaker")
    }

    func sendText(_ text: String) async -> Bool {
        guard !disposed,
              phase == .listening,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let bridge
        else { return false }
        do {
            let accepted = try await bridge.sendText(text)
            let rejectedMessage = "Your message wasn’t sent. Reconnect voice and try again."
            if !accepted {
                connectionError = rejectedMessage
            } else if connectionError == rejectedMessage {
                connectionError = ""
            }
            return accepted
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }

    func loadSettings() async {
        guard !settingsBusy else { return }
        settingsBusy = true
        settingsError = ""
        defer { settingsBusy = false }
        do {
            settings = try await client.get("/v1/settings/voice")
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func updateSettings(provider: String, voice: String) async {
        struct Update: Encodable {
            let agent = "openai"
            var provider: String
            var voice: String
        }
        guard !settingsBusy else { return }
        settingsBusy = true
        settingsError = ""
        defer { settingsBusy = false }
        do {
            settings = try await client.put("/v1/settings/voice", body: Update(provider: provider, voice: voice))
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func makeWebView() -> WKWebView {
        if let bridge {
            return bridge.webView
        }
        let bridge = LiveVoiceWebBridge(session: self)
        self.bridge = bridge
        return bridge.webView
    }

    func receive(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        switch type {
        case "loaded":
            guard message["secure"] as? Bool == true, message["capture"] as? Bool == true else {
                fail("Live voice capture is unavailable on this device.")
                return
            }
            loaded = true
            startIfReady()
        case "state":
            guard !disposed, let value = message["value"] as? [String: Any] else { return }
            phase = Phase(rawValue: value["phase"] as? String ?? "") ?? .error
            if phase == .connecting {
                // The bridge starts a fresh call here; the outbox owns saved transcripts.
                messages.removeAll()
                finalizedTranscripts.removeAll()
            }
            muted = value["muted"] as? Bool ?? false
            speakerMuted = value["speakerMuted"] as? Bool ?? false
            working = value["working"] as? Bool ?? false
            if muted { inputLevel = 0; inputActive = false }
            if speakerMuted { outputLevel = 0; outputActive = false }
            connectionError = value["error"] as? String ?? ""
            if phase == .ending || phase == .off || phase == .error {
                outbox.flushPending()
            }
            if phase == .off || phase == .error {
                wantsStart = false
                transportStarted = false
                resetLevels()
            }
            updateActivity()
        case "level":
            guard !disposed, phase == .listening else { return }
            inputLevel = muted ? 0 : boundedLevel(message["input"])
            outputLevel = speakerMuted ? 0 : boundedLevel(message["output"])
            inputActive = !muted && message["inputActive"] as? Bool == true
            outputActive = !speakerMuted && message["outputActive"] as? Bool == true
        case "transcript":
            guard let value = message["value"],
                  let data = try? JSONSerialization.data(withJSONObject: value),
                  let transcript = try? JSONDecoder().decode(LiveVoiceMessage.self, from: data)
            else { return }
            if message["final"] as? Bool == true { finalizedTranscripts.insert(transcript.id) }
            // The outbox exposes journal/write failures independently of transport state.
            try? outbox.enqueue([transcript], final: message["final"] as? Bool == true)
            if let index = messages.firstIndex(where: { $0.id == transcript.id }) {
                messages[index] = transcript
            } else {
                messages.append(transcript)
            }
        case "request":
            handleRequest(message)
        case "cancel":
            if let id = message["id"] as? String {
                requests[id]?.cancel()
                requests.removeValue(forKey: id)
            }
        case "subscribe":
            guard !disposed, let id = message["id"] as? String else { return }
            subscribe(id: id, after: message["after"] as? Int ?? 0)
        case "unsubscribe":
            if let id = message["id"] as? String {
                subscriptions[id]?.cancel()
                subscriptions.removeValue(forKey: id)
            }
        default:
            break
        }
    }

    func fail(_ message: String) {
        guard !disposed else { return }
        wantsStart = false
        startTask?.cancel()
        bridge?.command("dispose")
        cancelRequests()
        cancelSubscriptions()
        transportStarted = false
        phase = .error
        activity.end()
        outbox.flushPending()
        connectionError = message
        working = false
        resetLevels()
    }

    func transportTerminated() {
        loaded = false
        fail("Voice disconnected. Start voice again to reconnect.")
        bridge?.reload()
    }

    private func boundedLevel(_ value: Any?) -> Double {
        guard let value = value as? Double, value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    private func resetLevels() {
        inputLevel = 0
        outputLevel = 0
        inputActive = false
        outputActive = false
    }

    private func startIfReady() {
        guard loaded, wantsStart, !disposed else { return }
        wantsStart = false
        transportStarted = true
        bridge?.command("start", value: sessionID)
    }

    private func updateActivity() {
        activity.update(sessionID: sessionID, phase: phase, muted: muted, working: working)
    }

    private func handleRequest(_ message: [String: Any]) {
        guard let id = message["id"] as? String,
              let operation = message["operation"] as? String,
              !disposed
        else { return }
        let body = message["body"] ?? NSNull()
        requests[id] = Task { @MainActor in
            defer {
                requests.removeValue(forKey: id)
            }
            do {
                let result: LiveVoiceJSON
                switch operation {
                case "connect":
                    guard var payload = body as? [String: Any] else {
                        throw APIError.invalidResponse
                    }
                    payload["session_id"] = sessionID
                    result = try await client.post("/v1/voice/connect", body: LiveVoiceJSON.decode(payload))
                case "snapshot":
                    result = try await client.get("/v1/sessions/\(sessionID)/messages?turns=32")
                case "input":
                    _ = try await client.postData("/v1/sessions/\(sessionID)/agent/input", body: LiveVoiceJSON.decode(body))
                    result = .null
                case "diagnostics":
                    _ = try await client.postData("/v1/sessions/\(sessionID)/voice/diagnostics", body: LiveVoiceJSON.decode(body))
                    result = .null
                default:
                    throw APIError.invalidResponse
                }
                bridge?.deliver(["type": "response", "id": id, "value": result.foundationValue])
            } catch {
                var response: [String: Any] = ["type": "response", "id": id, "error": error.localizedDescription]
                if case let APIError.http(status, _) = error {
                    response["status"] = status
                }
                bridge?.deliver(response)
            }
        }
    }

    private func cancelRequests() {
        for task in requests.values {
            task.cancel()
        }
    }

    private func cancelSubscriptions() {
        for task in subscriptions.values {
            task.cancel()
        }
        subscriptions.removeAll()
    }

    private func subscribe(id: String, after: Int) {
        subscriptions[id]?.cancel()
        subscriptions[id] = Task { @MainActor in
            var cursor = after
            while !Task.isCancelled, !disposed {
                do {
                    bridge?.deliver(["type": "connection", "id": id, "connected": true])
                    let stream = client.streamGet("/v1/sessions/\(sessionID)/events?after_seq=\(cursor)", as: LiveVoiceJSON.self)
                    for try await event in stream {
                        guard !Task.isCancelled, !disposed else { return }
                        cursor = max(cursor, event["seq"]?.integer ?? 0)
                        bridge?.deliver(["type": "event", "id": id, "value": event.foundationValue])
                    }
                } catch {
                    if Task.isCancelled || disposed {
                        return
                    }
                }
                bridge?.deliver(["type": "connection", "id": id, "connected": false])
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
    }
}

struct LiveVoiceTransportView: UIViewRepresentable {
    var session: LiveVoiceSession

    func makeUIView(context: Context) -> WKWebView {
        session.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
