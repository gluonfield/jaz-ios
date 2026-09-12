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
    private(set) var error = ""
    private(set) var level: Double = 0
    private(set) var messages: [LiveVoiceMessage] = []
    private(set) var settings: LiveVoiceSettings?
    private(set) var refreshVersion = 0

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let sessionID: String
    @ObservationIgnored private let outbox: LiveVoiceTranscriptOutbox
    @ObservationIgnored private var bridge: LiveVoiceWebBridge?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var persistenceRequests = Set<String>()
    @ObservationIgnored private var subscriptions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var wantsStart = false
    @ObservationIgnored private var audioActive = false
    @ObservationIgnored private var transportStarted = false
    @ObservationIgnored private var settingsFailure = ""
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

    init(client: APIClient, sessionID: String) {
        self.client = client
        self.sessionID = sessionID
        outbox = LiveVoiceTranscriptOutbox.shared(client: client, sessionID: sessionID)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  raw == AVAudioSession.InterruptionType.began.rawValue
            else { return }
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
    }

    func start() {
        guard !disposed, phase != .connecting, phase != .listening else { return }
        error = ""
        phase = .connecting
        muted = false
        speakerMuted = false
        wantsStart = true
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let permitted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, wantsStart, !disposed else { return }
            guard permitted else {
                fail("Allow Jaz to use the microphone in iPhone Settings, then try again.")
                return
            }
            do {
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try audio.setActive(true)
                audioActive = true
                Task { [outbox] in
                    try? await outbox.flush()
                }
                guard !Task.isCancelled, wantsStart, !disposed else { return }
                startIfReady()
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    func end() {
        guard phase == .connecting || phase == .listening else { return }
        wantsStart = false
        startTask?.cancel()
        phase = .ending
        muted = true
        if transportStarted {
            bridge?.command("end")
        } else {
            phase = .off
            releaseAudio()
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        wantsStart = false
        startTask?.cancel()
        bridge?.command("dispose")
        cancelRequests()
        cancelSubscriptions()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        releaseAudio()
        phase = .off
        level = 0
        working = false
        // The outbox owns acknowledged persistence independently of the screen.
        Task { [outbox] in
            try? await outbox.flush()
        }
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
                error = rejectedMessage
            } else if error == rejectedMessage {
                error = ""
            }
            return accepted
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }

    func loadSettings() async {
        do {
            settings = try await client.get("/v1/settings/voice")
            clearSettingsFailure()
        } catch {
            settingsFailure = error.localizedDescription
            self.error = settingsFailure
        }
    }

    func updateSettings(provider: String, voice: String) async {
        struct Update: Encodable {
            let agent = "openai"
            var provider: String
            var voice: String
        }
        do {
            settings = try await client.put("/v1/settings/voice", body: Update(provider: provider, voice: voice))
            clearSettingsFailure()
        } catch {
            settingsFailure = error.localizedDescription
            self.error = settingsFailure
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
            muted = value["muted"] as? Bool ?? false
            speakerMuted = value["speakerMuted"] as? Bool ?? false
            working = value["working"] as? Bool ?? false
            error = value["error"] as? String ?? ""
            if phase == .off || phase == .error {
                wantsStart = false
                transportStarted = false
                releaseAudio()
                level = 0
            }
        case "level":
            guard !disposed, let value = message["value"] as? Double else { return }
            level = value
        case "transcript":
            guard let value = message["value"],
                  let data = try? JSONSerialization.data(withJSONObject: value),
                  let transcript = try? JSONDecoder().decode(LiveVoiceMessage.self, from: data)
            else { return }
            do {
                try outbox.enqueue([transcript])
            } catch {
                self.error = "Could not preserve voice transcript: \(error.localizedDescription)"
            }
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
        case "refresh":
            refreshVersion += 1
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
        error = message
        working = false
        level = 0
        releaseAudio()
    }

    func transportTerminated() {
        loaded = false
        fail("Voice disconnected. Start voice again to reconnect.")
        bridge?.reload()
    }

    private func clearSettingsFailure() {
        if error == settingsFailure {
            error = ""
        }
        settingsFailure = ""
    }

    private func startIfReady() {
        guard loaded, wantsStart, audioActive, !disposed else { return }
        wantsStart = false
        transportStarted = true
        bridge?.command("start", value: sessionID)
    }

    private func releaseAudio() {
        guard audioActive else { return }
        audioActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleRequest(_ message: [String: Any]) {
        guard let id = message["id"] as? String,
              let operation = message["operation"] as? String,
              !disposed || operation == "transcript"
        else { return }
        let body = message["body"] ?? NSNull()
        if operation == "transcript" {
            persistenceRequests.insert(id)
        }
        requests[id] = Task { @MainActor in
            defer {
                requests.removeValue(forKey: id)
                persistenceRequests.remove(id)
            }
            do {
                let result: LiveVoiceJSON
                switch operation {
                case "connect":
                    result = try await client.post("/v1/voice/connect", body: LiveVoiceJSON.decode(body))
                case "snapshot":
                    result = try await client.get("/v1/sessions/\(sessionID)/messages?turns=32")
                case "input":
                    _ = try await client.postData("/v1/sessions/\(sessionID)/agent/input", body: LiveVoiceJSON.decode(body))
                    result = .null
                case "transcript":
                    // Every delta was journaled synchronously by `transcript`.
                    // Flush the current versions, including updates that arrived
                    // while a previous HTTP write was in flight.
                    try await outbox.flush()
                    result = .null
                default:
                    throw APIError.invalidResponse
                }
                bridge?.deliver(["type": "response", "id": id, "value": result.foundationValue])
            } catch {
                bridge?.deliver(["type": "response", "id": id, "error": error.localizedDescription])
            }
        }
    }

    private func cancelRequests() {
        for (id, task) in requests where !persistenceRequests.contains(id) {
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
