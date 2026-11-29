import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class LiveVoiceSession {
    enum Phase: String {
        case off, connecting, listening, ending, error
    }

    private enum StartupSignal: Hashable {
        case provider, microphone
    }

    private(set) var phase: Phase = .off
    private(set) var muted = false
    private(set) var endRequested = false
    private(set) var speakerMuted = false
    private(set) var working = false
    private var connectionError = ""
    private(set) var level: Double = 0
    /// `level` also carries the agent's playback; this is the user's voice alone.
    private(set) var microphoneLevel: Double = 0
    private(set) var messages: [LiveVoiceMessage] = []
    private(set) var initialHistory: ThreadDetail?
    private(set) var missingConversation = false
    private(set) var settings: LiveVoiceSettings?
    private(set) var settingsError = ""
    private(set) var settingsBusy = false

    var error: String {
        [connectionError, outbox.error].filter { !$0.isEmpty }.joined(separator: " ")
    }

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored let sessionID: String
    @ObservationIgnored private let cachedHistory: ThreadDetail?
    @ObservationIgnored private let outbox: LiveVoiceTranscriptOutbox
    @ObservationIgnored private let idleTimerGuard: IdleTimerGuard
    @ObservationIgnored private let makeTransport: @MainActor () -> any LiveVoicePeerTransport
    @ObservationIgnored private let requestRecordPermission: @MainActor () async -> Bool
    @ObservationIgnored private var idleTimerLease: IdleTimerGuard.Lease?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var connectTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var peer: (any LiveVoicePeerTransport)?
    @ObservationIgnored private var signaling: (any LiveVoiceSignaling)?
    @ObservationIgnored private var recorder: LiveVoiceRecorder?
    @ObservationIgnored private var admission: LiveVoiceAdmission?
    @ObservationIgnored private var taskStream: LiveVoiceTaskStream?
    @ObservationIgnored private var submitChain: Task<Void, Never>?
    @ObservationIgnored private var eventSubscriptions: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var diagnosticQueue: [LiveVoiceDiagnostic] = []
    @ObservationIgnored private var diagnosticFlushTask: Task<Void, Never>?
    @ObservationIgnored private var seenTranscriptIDs: Set<String> = []
    @ObservationIgnored private var followError = ""
    @ObservationIgnored private var startedAt = ContinuousClock.now
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var callGeneration = UUID()
    @ObservationIgnored private var pendingStartup: Set<StartupSignal> = []
    @ObservationIgnored private(set) lazy var activity = VoiceActivityController(
        onCommand: { [weak self] command in
            switch command {
            case .toggleMute: self?.toggleMute()
            case .end: self?.end()
            }
        },
        onDismissed: { [weak self] in
            self?.endRequested = true
            self?.finishCall()
        }
    )

    init(
        client: APIClient,
        sessionID: String,
        cachedHistory: ThreadDetail? = nil,
        idleTimerGuard: IdleTimerGuard? = nil,
        makeTransport: (@MainActor () -> any LiveVoicePeerTransport)? = nil,
        requestRecordPermission: (@MainActor () async -> Bool)? = nil
    ) {
        self.client = client
        self.sessionID = sessionID
        self.cachedHistory = cachedHistory
        initialHistory = cachedHistory
        self.idleTimerGuard = idleTimerGuard ?? .shared
        self.makeTransport = makeTransport ?? { NativeWebRTCTransport() }
        self.requestRecordPermission = requestRecordPermission ?? {
            let status = AVAudioApplication.shared.recordPermission
            if status == .undetermined {
                return await AVAudioApplication.requestRecordPermission()
            }
            return status == .granted
        }
        outbox = LiveVoiceTranscriptOutbox.shared(client: client, sessionID: sessionID)
    }

    isolated deinit {
        tearDownActiveCall()
        activity.end()
    }

    func startFromShortcut(hasRecordPermission: Bool) async throws {
        try Task.checkCancellation()
        guard canStart else { throw LiveVoiceError("Voice is already running.") }
        do {
            try activity.start(sessionID: sessionID)
        } catch {
            throw LiveVoiceError("The Live Activity could not start: \(SystemErrorText.describing(error))")
        }
        if hasRecordPermission {
            let transport = makeTransport()
            do {
                try transport.prepareAudio()
                beginConnection(transport: transport, permission: { true }, timeout: .seconds(25))
            } catch {
                transport.close()
                fail(error.localizedDescription)
            }
        } else {
            fail("Allow Jaz to use the microphone in iPhone Settings.")
        }

        for await phase in Observations({ self.phase }) {
            guard !Task.isCancelled else { break }
            switch phase {
            case .listening:
                return
            case .error:
                let reason = error
                await activity.waitForFailurePresentation()
                throw LiveVoiceError(reason)
            case .off, .ending:
                throw CancellationError()
            case .connecting:
                break
            }
        }
        finishCall()
        throw CancellationError()
    }

    func start() {
        guard canStart else { return }
        try? activity.start(sessionID: sessionID)
        beginConnection(
            transport: makeTransport(),
            permission: requestRecordPermission,
            timeout: .seconds(45)
        )
    }

    private var canStart: Bool {
        !disposed && (phase == .off || phase == .error)
    }

    private func beginConnection(
        transport: any LiveVoicePeerTransport,
        permission: @escaping @MainActor () async -> Bool,
        timeout: Duration
    ) {
        let generation = UUID()
        callGeneration = generation
        endRequested = false
        initialHistory = cachedHistory
        missingConversation = false
        connectionError = ""
        followError = ""
        messages.removeAll()
        seenTranscriptIDs.removeAll()
        muted = false
        speakerMuted = false
        working = false
        pendingStartup = [.provider, .microphone]
        startedAt = .now

        peer = transport
        idleTimerLease = idleTimerGuard.acquire()
        phase = .connecting

        Task { [outbox] in
            try? await outbox.flush()
        }

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await connectCall(transport: transport, generation: generation, permission: permission, timeout: timeout)
        }
    }

    func end() {
        guard phase == .connecting || phase == .listening || phase == .ending else { return }
        endRequested = true
        guard phase != .ending else { return }
        startTask?.cancel()
        startTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        phase = .ending
        updateActivity()
        outbox.flushPending()
        flushDiagnosticsNow()
        muted = true
        peer?.setMicrophoneMuted(true)
        peer?.setSpeakerMuted(true)
        taskStream?.stop()
        cancelEventSubscriptions()
        if let signaling {
            signaling.end()
        } else {
            finishCall()
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        finishCall()
    }

    private func finishCall() {
        tearDownActiveCall()
        activity.end()
        phase = .off
        clearLevels()
        working = false
        // Accepted transcripts remain owned by the outbox after this screen closes.
        outbox.flushPending()
        flushDiagnosticsNow()
    }

    func toggleMute() {
        guard phase == .listening else { return }
        muted.toggle()
        peer?.setMicrophoneMuted(muted)
        updateActivity()
    }

    func toggleSpeaker() {
        guard phase == .listening else { return }
        speakerMuted.toggle()
        peer?.setSpeakerMuted(speakerMuted)
    }

    func sendText(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !disposed,
              phase == .listening,
              !trimmed.isEmpty,
              let recorder,
              let admission
        else { return false }

        let message = recorder.acceptText(trimmed)
        try? outbox.enqueue([message], final: true)
        messages = recorder.lines

        let turnID = UUID().uuidString.lowercased()
        admission.begin(turnID)
        admission.transcript(.transcriptDone(role: "user", text: message.text, userTurnID: turnID), messageID: message.id)
        admission.delegate(LiveVoiceDelegation(id: turnID, text: message.text, at: nil, turnBased: false, userTurnID: turnID), providerDelegation: false)
        return true
    }

    func loadSettings() async {
        guard !settingsBusy else { return }
        settingsBusy = true
        settingsError = ""
        defer { settingsBusy = false }
        do {
            settings = try await fetchSettings()
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func updateSettings(provider: String, voice: String) async {
        struct Update: Encodable {
            var agent: String
            var provider: String
            var voice: String
        }
        guard !settingsBusy else { return }
        settingsBusy = true
        settingsError = ""
        defer { settingsBusy = false }
        do {
            let value: LiveVoiceSettings = try await client.put(
                "/v1/settings/voice",
                body: Update(agent: provider == "claude" ? "claude" : "openai", provider: provider, voice: voice)
            )
            settings = await resolveAvailability(value)
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func fail(_ message: String) {
        guard !disposed else { return }
        activity.fail(message)
        tearDownActiveCall()
        outbox.flushPending()
        flushDiagnosticsNow()
        connectionError = message
        working = false
        clearLevels()
        phase = .error
    }

    // MARK: - Parallel fast connect waterfall

    private func connectCall(
        transport: any LiveVoicePeerTransport,
        generation: UUID,
        permission: @escaping @MainActor () async -> Bool,
        timeout: Duration
    ) async {
        var step = "checking voice settings"
        connectTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled, callGeneration == generation, phase == .connecting else { return }
            fail("Voice timed out while \(step). Please try again.")
        }

        let callRecorder = LiveVoiceRecorder()
        self.recorder = callRecorder

        let client = self.client
        let sessionID = self.sessionID
        let stream = LiveVoiceTaskStream(
            callID: callRecorder.callID,
            readSnapshot: { [weak self] in
                try await Self.fetchSnapshot(client: client, sessionID: sessionID, owner: { [weak self] in self })
            },
            subscribeEvents: { [weak self] afterSeq, onEvent, onConnection in
                guard let self else { return {} }
                return subscribeSessionEvents(after: afterSeq, onEvent: onEvent, onConnection: onConnection)
            },
            appendContext: { [weak self] text, speak, delegationID, sourceSeq in
                guard let self, callGeneration == generation else { return }
                signaling?.append(text: text, speak: speak, delegationID: delegationID, sourceSeq: sourceSeq)
            },
            onState: { [weak self] activity, error in
                guard let self, !disposed, callGeneration == generation else { return }
                working = activity != nil
                if !error.isEmpty || connectionError == followError {
                    connectionError = error
                }
                followError = error
                updateActivity()
            }
        )
        self.taskStream = stream

        let callAdmission = LiveVoiceAdmission(
            recorder: callRecorder,
            question: { [weak stream] in stream?.unansweredQuestion() },
            submit: { [weak self] task, text, context in
                self?.enqueueAgentInput(task: task, text: text, context: context, generation: generation)
            }
        )
        self.admission = callAdmission

        transport.onConnectionFailed = { [weak self] message in
            guard let self, callGeneration == generation else { return }
            recordTrace("connection_failed", LiveVoiceTraceDetail(detail: message))
            fail(message)
        }
        transport.onLevels = { [weak self] level, microphone in
            guard let self, !disposed, callGeneration == generation else { return }
            self.level = level
            self.microphoneLevel = microphone
        }
        transport.onMicrophoneStarted = { [weak self] in
            guard let self, callGeneration == generation, phase == .connecting else { return }
            recordTrace("microphone_started", LiveVoiceTraceDetail())
            markStartupReady(.microphone)
        }

        do {
            // Run settings, thread context snapshot, and microphone permission in parallel.
            async let settingsResult = fetchSettings()
            async let contextResult = stream.loadInitialContext()
            async let permissionResult = permission()

            let currentSettings = try await settingsResult
            guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
            settings = currentSettings
            if let reason = currentSettings.unavailableReason {
                fail(reason)
                return
            }

            step = "checking microphone permission"
            let permitted = await permissionResult
            guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
            guard permitted else {
                fail("Allow Jaz to use the microphone in iPhone Settings, then try again.")
                return
            }

            let provider = try LiveVoiceProvider.parse(currentSettings.provider)
            // Build the SDP offer in parallel while the context snapshot finishes.
            step = "preparing audio and gathering WebRTC ICE candidates"
            let offer = try await transport.createOffer(withDataChannel: provider != .claude)
            step = "loading conversation history"
            let startupContext = try await contextResult
            guard !Task.isCancelled, !disposed, callGeneration == generation else { return }

            let onEvent: (LiveVoiceEvent) -> Void = { [weak self] event in
                self?.handleProviderEvent(event, generation: generation)
            }
            let trace: LiveVoiceTrace = { [weak self] stage, detail in
                guard let self, callGeneration == generation else { return }
                recordTrace(stage, detail)
            }
            let adapter: any LiveVoiceSignaling
            if provider == .claude {
                adapter = ClaudeVoiceSignaling(
                    peer: transport,
                    client: client,
                    onEvent: onEvent,
                    trace: trace
                )
            } else {
                adapter = OpenAIVoiceSignaling(
                    peer: transport,
                    client: client,
                    provider: provider,
                    expectedBotName: startupContext.botName,
                    onEvent: onEvent,
                    trace: trace
                )
            }
            self.signaling = adapter

            step = "exchanging WebRTC session descriptions with the voice provider"
            try await adapter.start(sessionID: sessionID, sdp: offer, context: startupContext.text)
            step = "waiting for WebRTC media and provider readiness"
            if callGeneration == generation {
                startTask = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
            fail(error.localizedDescription)
        }
    }

    private func handleProviderEvent(_ event: LiveVoiceEvent, generation: UUID) {
        guard !disposed, callGeneration == generation else { return }

        switch event {
        case .closed:
            finishCall()
        case let .error(message):
            fail(message)
        case .ready:
            markStartupReady(.provider)
        case let .turnStarted(role, userTurnID):
            if role == "user" {
                admission?.begin(userTurnID)
            }
        case let .delegation(id, text, at, turnBased, userTurnID):
            admission?.delegate(LiveVoiceDelegation(id: id, text: text, at: at, turnBased: turnBased, userTurnID: userTurnID))
        case .transcript, .transcriptDone:
            guard let recorder, let message = recorder.accept(event) else { return }
            let isFinal: Bool
            if case .transcriptDone = event {
                isFinal = true
            } else {
                isFinal = false
            }
            if seenTranscriptIDs.insert(message.id).inserted {
                recordTrace("transcript_started", LiveVoiceTraceDetail(eventID: message.id, detail: message.role))
            }
            if isFinal {
                recordTrace("transcript_final", LiveVoiceTraceDetail(eventID: message.id, detail: message.role))
            }
            admission?.transcript(event, messageID: message.id)
            try? outbox.enqueue([message], final: isFinal)
            messages = recorder.lines
        }
    }

    private func markStartupReady(_ signal: StartupSignal) {
        guard phase == .connecting, pendingStartup.remove(signal) != nil, pendingStartup.isEmpty else { return }
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        phase = .listening
        taskStream?.start()
        updateActivity()
    }

    private func enqueueAgentInput(task: LiveVoiceTask, text: String, context: String, generation: UUID) {
        let previous = submitChain
        submitChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, !disposed, callGeneration == generation else { return }
            recordTrace("admission_start", LiveVoiceTraceDetail(requestID: task.id, userTurnID: task.id, detail: "agent input"))
            struct VoiceContextBlock: Encodable {
                let type: String
                let id: String
                let request_id: String
                let text: String
            }
            struct AgentInputRequest: Encodable {
                let message: String
                let contexts: [VoiceContextBlock]
            }
            let body = AgentInputRequest(
                message: text,
                contexts: [VoiceContextBlock(type: "voice", id: task.callID, request_id: task.id, text: context)]
            )
            do {
                var attempt = 0
                while true {
                    do {
                        _ = try await client.postData("/v1/sessions/\(sessionID)/agent/input", body: body)
                        break
                    } catch {
                        let isClientError: Bool
                        if case let APIError.http(status, _) = error, status < 500 {
                            isClientError = true
                        } else {
                            isClientError = false
                        }
                        if attempt > 0 || Task.isCancelled || isClientError {
                            throw error
                        }
                        attempt += 1
                    }
                }
                guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
                admission?.accepted(task.id)
                recordTrace("admitted", LiveVoiceTraceDetail(requestID: task.id, userTurnID: task.id))
                connectionError = ""
                let ack = (try? String(
                    data: JSONSerialization.data(withJSONObject: ["request": text, "status": "admitted"], options: [.sortedKeys]),
                    encoding: .utf8
                )) ?? "{\"status\":\"admitted\"}"
                signaling?.append(text: "Agent request accepted: \(ack)", speak: false, delegationID: task.delegationID, sourceSeq: nil)
                taskStream?.follow(task)
            } catch {
                guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
                signaling?.append(text: "Could not confirm agent input: \(error.localizedDescription)", speak: true, delegationID: task.delegationID, sourceSeq: nil)
                connectionError = error.localizedDescription
            }
        }
    }

    // MARK: - Networking & helpers

    private func fetchSettings() async throws -> LiveVoiceSettings {
        let value: LiveVoiceSettings = try await client.get("/v1/settings/voice")
        return await resolveAvailability(value)
    }

    private func resolveAvailability(_ settings: LiveVoiceSettings) async -> LiveVoiceSettings {
        var value = settings
        if value.provider == "claude", let index = value.providers.firstIndex(where: { $0.id == "claude" }) {
            do {
                let status: LiveVoiceRelayStatus = try await client.get("/v1/voice/claude/status")
                value.providers[index].available = status.available
                value.providers[index].reason = status.reason
            } catch {
                value.providers[index].available = false
                value.providers[index].reason = error.localizedDescription
            }
        }
        return value
    }

    private static func fetchSnapshot(
        client: APIClient,
        sessionID: String,
        owner: @escaping @MainActor () -> LiveVoiceSession?
    ) async throws -> LiveVoiceContext.Snapshot {
        let captureHistory = owner()?.phase == .connecting
        let path = "/v1/sessions/\(sessionID)/messages?turns=14"
        do {
            if captureHistory {
                let snapshot: LiveVoiceSnapshot = try await client.get(path)
                try Task.checkCancellation()
                owner()?.publishInitialHistory(snapshot.history)
                return snapshot.context
            }
            let snapshot: LiveVoiceContext.Snapshot = try await client.get(path)
            try Task.checkCancellation()
            return snapshot
        } catch let error as APIError {
            if captureHistory, !Task.isCancelled, case .http(status: 404, _) = error {
                owner()?.missingConversation = true
            }
            throw error
        }
    }

    private func publishInitialHistory(_ history: ThreadDetail?) {
        guard phase == .connecting, var history else { return }
        if let cachedHistory {
            guard history.session.sourceType == "bot" else { return }
            history.preserveHistory(from: cachedHistory)
        }
        initialHistory = history
    }

    private func subscribeSessionEvents(
        after: Int,
        onEvent: @escaping @MainActor (LiveVoiceContext.EventInfo) -> Void,
        onConnection: @escaping @MainActor (Bool) -> Void
    ) -> () -> Void {
        let subscriptionID = UUID()
        let client = self.client
        let sessionID = self.sessionID
        eventSubscriptions[subscriptionID] = Task { @MainActor [weak self] in
            var cursor = after
            while !Task.isCancelled {
                guard self?.disposed == false else { return }
                onConnection(true)
                do {
                    let stream = client.streamGet("/v1/sessions/\(sessionID)/events?after_seq=\(cursor)", as: LiveVoiceContext.EventInfo.self)
                    for try await event in stream {
                        guard !Task.isCancelled, self?.disposed == false else { return }
                        cursor = max(cursor, event.seq)
                        onEvent(event)
                    }
                } catch {
                    if Task.isCancelled {
                        return
                    }
                }
                guard self?.disposed == false else { return }
                onConnection(false)
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
        return { [weak self] in
            self?.eventSubscriptions.removeValue(forKey: subscriptionID)?.cancel()
        }
    }

    private func recordTrace(_ stage: String, _ detail: LiveVoiceTraceDetail) {
        guard let callID = recorder?.callID else { return }
        let elapsed = startedAt.duration(to: .now)
        let elapsedMS = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
        diagnosticQueue.append(LiveVoiceDiagnostic(
            id: UUID().uuidString.lowercased(),
            callID: callID,
            stage: stage,
            requestID: detail.requestID,
            userTurnID: detail.userTurnID,
            eventID: detail.eventID,
            sourceSeq: detail.sourceSeq,
            at: ISODate.formatFractional(),
            elapsedMS: max(0, elapsedMS),
            providerStartMS: detail.providerStartMS,
            providerEndMS: detail.providerEndMS,
            detail: detail.detail
        ))
        if diagnosticFlushTask == nil {
            diagnosticFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                self?.flushDiagnosticsNow()
            }
        }
    }

    private func flushDiagnosticsNow() {
        diagnosticFlushTask?.cancel()
        diagnosticFlushTask = nil
        guard !diagnosticQueue.isEmpty else { return }
        var batches: [[LiveVoiceDiagnostic]] = []
        while !diagnosticQueue.isEmpty {
            let batch = Array(diagnosticQueue.prefix(32))
            diagnosticQueue.removeFirst(batch.count)
            batches.append(batch)
        }
        let client = self.client
        let path = "/v1/sessions/\(sessionID)/voice/diagnostics"
        Task {
            for batch in batches {
                _ = try? await client.postData(path, body: batch)
            }
        }
    }

    private func tearDownActiveCall() {
        callGeneration = UUID()
        startTask?.cancel()
        startTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        submitChain?.cancel()
        submitChain = nil
        taskStream?.stop()
        taskStream = nil
        cancelEventSubscriptions()
        signaling?.dispose()
        signaling = nil
        peer?.close()
        peer = nil
        idleTimerLease?.invalidate()
        idleTimerLease = nil
        recorder = nil
        admission = nil
    }

    private func cancelEventSubscriptions() {
        for task in eventSubscriptions.values {
            task.cancel()
        }
        eventSubscriptions.removeAll()
    }

    private func clearLevels() {
        level = 0
        microphoneLevel = 0
    }

    private func updateActivity() {
        activity.update(phase: phase, muted: muted, working: working)
    }
}
