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

    private enum StartupStep: String {
        case permission = "checking microphone permission"
        case audio = "preparing microphone audio"
        case settings = "checking voice settings"
        case offer = "preparing the WebRTC offer"
        case history = "loading conversation history"
        case signaling = "exchanging WebRTC session descriptions with the voice provider"
        case readiness = "waiting for WebRTC media and provider readiness"
    }

    private(set) var phase: Phase = .off
    private(set) var muted = false
    private(set) var endRequested = false
    private(set) var speakerMuted = false
    private(set) var working = false
    private(set) var audioInterrupted = false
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
    @ObservationIgnored private let cachedSettings: LiveVoiceSettings?
    @ObservationIgnored private let onSettingsChanged: (@MainActor (LiveVoiceSettings?) -> Void)?
    @ObservationIgnored private let botName: String?
    @ObservationIgnored private let outbox: LiveVoiceTranscriptOutbox
    @ObservationIgnored private let idleTimerGuard: IdleTimerGuard
    @ObservationIgnored private let makeTransport: @MainActor () -> any LiveVoicePeerTransport
    @ObservationIgnored private let requestRecordPermission: @MainActor () async -> Bool
    @ObservationIgnored private var idleTimerLease: IdleTimerGuard.Lease?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var connectTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var peer: (any LiveVoicePeerTransport)?
    @ObservationIgnored private var audioRelease: Task<Void, Never>?
    @ObservationIgnored private var signaling: (any LiveVoiceSignaling)?
    @ObservationIgnored private var arbiter: LiveVoiceArbiter?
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
    @ObservationIgnored private var assistantSpeakingSince: ContinuousClock.Instant?
    @ObservationIgnored private var bargeInStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var callGeneration = UUID()
    @ObservationIgnored private var pendingStartup: Set<StartupSignal> = []
    @ObservationIgnored private var startupStep: StartupStep = .permission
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
        botName: String? = nil,
        cachedHistory: ThreadDetail? = nil,
        cachedSettings: LiveVoiceSettings? = nil,
        onSettingsChanged: (@MainActor (LiveVoiceSettings?) -> Void)? = nil,
        idleTimerGuard: IdleTimerGuard? = nil,
        makeTransport: (@MainActor () -> any LiveVoicePeerTransport)? = nil,
        requestRecordPermission: (@MainActor () async -> Bool)? = nil
    ) {
        self.client = client
        self.sessionID = sessionID
        self.botName = botName
        self.cachedHistory = cachedHistory
        self.cachedSettings = cachedSettings
        self.onSettingsChanged = onSettingsChanged
        initialHistory = cachedHistory
        settings = cachedSettings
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

    func startFromShortcut(hasRecordPermission: Bool, intentStartedAt: ContinuousClock.Instant = .now) async throws {
        try Task.checkCancellation()
        guard canStart else { throw LiveVoiceError("Voice is already running.") }
        do {
            try activity.start(sessionID: sessionID)
        } catch {
            throw LiveVoiceError("The Live Activity could not start: \(SystemErrorText.describing(error))")
        }
        if hasRecordPermission {
            beginConnection(
                transport: makeTransport(), permission: { true }, timeout: .seconds(25), intentStartedAt: intentStartedAt
            )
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
                await audioRelease?.value
                await activity.waitForFailurePresentation()
                throw LiveVoiceError(reason)
            case .off, .ending:
                finishCall()
                await audioRelease?.value
                throw CancellationError()
            case .connecting:
                break
            }
        }
        finishCall()
        await audioRelease?.value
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
        timeout: Duration,
        intentStartedAt: ContinuousClock.Instant? = nil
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
        audioInterrupted = false
        assistantSpeakingSince = nil
        bargeInStartedAt = nil
        pendingStartup = [.provider, .microphone]
        startedAt = intentStartedAt ?? .now

        peer = transport
        idleTimerLease = idleTimerGuard.acquire()
        phase = .connecting

        Task { [outbox] in
            try? await outbox.flush()
        }

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await connectCall(
                transport: transport, generation: generation, permission: permission,
                timeout: timeout, fromIntent: intentStartedAt != nil
            )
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
        flushUnfinalizedTranscripts()
        outbox.flushPending()
        flushDiagnosticsNow()
        muted = true
        peer?.setMicrophoneMuted(true)
        peer?.setSpeakerMuted(true)
        arbiter?.transportClosed()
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
        flushUnfinalizedTranscripts()
        tearDownActiveCall()
        activity.end()
        phase = .off
        clearLevels()
        working = false
        audioInterrupted = false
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

        arbiter?.noteCallerSpeech()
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
            let loaded = try await fetchSettings()
            settings = loaded
            onSettingsChanged?(loaded)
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
            let resolved = await resolveAvailability(value)
            settings = resolved
            onSettingsChanged?(resolved)
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func fail(_ message: String) {
        guard !disposed else { return }
        flushUnfinalizedTranscripts()
        activity.fail(message)
        tearDownActiveCall()
        outbox.flushPending()
        flushDiagnosticsNow()
        connectionError = message
        working = false
        audioInterrupted = false
        clearLevels()
        phase = .error
    }

    // MARK: - Parallel 1-RTT connect waterfall

    private func connectCall(
        transport: any LiveVoicePeerTransport,
        generation: UUID,
        permission: @escaping @MainActor () async -> Bool,
        timeout: Duration,
        fromIntent: Bool
    ) async {
        startupStep = .permission
        connectTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled, callGeneration == generation, phase == .connecting else { return }
            fail("Voice timed out while \(startupStep.rawValue). Please try again.")
        }

        let callRecorder = LiveVoiceRecorder()
        self.recorder = callRecorder
        recordTrace(fromIntent ? "intent_started" : "call_started", LiveVoiceTraceDetail(), at: startedAt)
        let trace: LiveVoiceTrace = { [weak self] stage, detail in
            guard let self, callGeneration == generation else { return }
            recordTrace(stage, detail)
        }

        let callArbiter = LiveVoiceArbiter { [weak self] item in
            guard let self, callGeneration == generation else { return }
            signaling?.append(
                text: item.text,
                speak: item.speak,
                delegationID: item.delegationID,
                sourceSeq: item.sourceSeq
            )
        }
        self.arbiter = callArbiter

        let client = self.client
        let sessionID = self.sessionID
        let stream = LiveVoiceTaskStream(
            callID: callRecorder.callID,
            readSnapshot: { [weak self] initial in
                try await Self.fetchSnapshot(
                    client: client, sessionID: sessionID, initial: initial,
                    owner: { [weak self] in self?.callGeneration == generation ? self : nil }
                )
            },
            subscribeEvents: { [weak self] afterSeq, onEvent, onConnection in
                guard let self else { return {} }
                return subscribeSessionEvents(after: afterSeq, onEvent: onEvent, onConnection: onConnection)
            },
            emitItem: { [weak self] item in
                guard let self, callGeneration == generation else { return }
                self.arbiter?.submit(item)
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
            canAdmitProviderDelegation: { [weak callArbiter] in
                callArbiter?.canAdmitDelegation(providerDelegation: true) ?? true
            },
            onRejectedDelegation: { [weak self] reason in
                guard let self, callGeneration == generation else { return }
                recordTrace("delegation_rejected", LiveVoiceTraceDetail(detail: reason))
            },
            submit: { [weak self] task, text, context in
                self?.enqueueAgentInput(task: task, text: text, context: context, generation: generation)
            }
        )
        self.admission = callAdmission

        // Gate outbound microphone audio to digital silence until provider_ready.
        transport.setMicrophoneGated(true)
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
        transport.onAudioInterruption = { [weak self] interrupted in
            guard let self, !disposed, callGeneration == generation else { return }
            audioInterrupted = interrupted
        }
        transport.startupTrace = trace

        var audioTask: Task<Void, Error>?
        var usedCachedSettings = false
        do {
            let reusableCached: LiveVoiceSettings? = {
                guard let candidate = settings ?? cachedSettings,
                      candidate.unavailableReason == nil,
                      candidate.provider != "claude"
                else { return nil }
                return candidate
            }()

            // Start settings (only if uncached) and history immediately alongside permission.
            let settingsTask: Task<LiveVoiceSettings, Error>? = reusableCached == nil
                ? Task { @MainActor in try await fetchSettings(trace: trace) }
                : nil
            let contextResult = stream.loadInitialContext()

            guard await permission() else {
                settingsTask?.cancel()
                if !Task.isCancelled, callGeneration == generation {
                    fail("Allow Jaz to use the microphone in iPhone Settings, then try again.")
                }
                return
            }
            try Task.checkCancellation()

            // Start audio hardware immediately (inside the intent window) so it
            // overlaps settings, offer/ICE generation, and POST /v1/voice/connect.
            startupStep = .audio
            let preparedAudio = Task { @MainActor in
                try await transport.prepareAudio()
            }
            audioTask = preparedAudio

            let currentSettings: LiveVoiceSettings
            if let cached = reusableCached {
                usedCachedSettings = true
                currentSettings = cached
                settings = cached
                recordTrace("settings_cached", LiveVoiceTraceDetail(detail: cached.provider))
            } else if let settingsTask {
                startupStep = .settings
                currentSettings = try await settingsTask.value
                guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
                settings = currentSettings
                onSettingsChanged?(currentSettings)
            } else {
                throw LiveVoiceError("Voice settings unavailable.")
            }

            if let reason = currentSettings.unavailableReason {
                preparedAudio.cancel()
                fail(reason)
                return
            }

            let provider = try LiveVoiceProvider.parse(currentSettings.provider)
            // Late-bound VoiceAudioDevice lets createOffer + event-driven ICE
            // overlap AVAudioSession/VoiceProcessingIO preparation.
            startupStep = .offer
            let offer = try await transport.createOffer(withDataChannel: provider != .claude)
            let startupContext: (text: String, botName: String?)
            if currentSettings.serverBotContext == true, let botName {
                startupContext = ("", botName)
            } else {
                startupStep = .history
                startupContext = try await contextResult.value
            }
            guard !Task.isCancelled, !disposed, callGeneration == generation else { return }

            let onEvent: (LiveVoiceEvent) -> Void = { [weak self] event in
                self?.handleProviderEvent(event, generation: generation)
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
                    onConnectMetadata: { [weak self] metadata in
                        self?.applyConnectMetadata(metadata, generation: generation)
                    },
                    onEvent: onEvent,
                    trace: trace
                )
            }
            self.signaling = adapter

            startupStep = .signaling
            try await adapter.start(
                sessionID: sessionID,
                sdp: offer,
                context: startupContext.text,
                beforeRemoteAnswer: {
                    try await preparedAudio.value
                }
            )
            if callGeneration == generation {
                startupStep = .readiness
                startTask = nil
            }
        } catch is CancellationError {
            audioTask?.cancel()
            return
        } catch {
            guard !Task.isCancelled, !disposed, callGeneration == generation else {
                audioTask?.cancel()
                return
            }
            // If a fast network error (e.g., DNS) raced ahead of an audio unit
            // startup failure, prefer surfacing the microphone startup error.
            if let audioTask, error is URLError {
                if case let .failure(audioError) = await audioTask.result,
                   !(audioError is CancellationError) {
                    guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
                    fail(audioError.localizedDescription)
                    return
                }
            } else {
                audioTask?.cancel()
            }
            if usedCachedSettings, shouldInvalidateCachedSettings(for: error) {
                onSettingsChanged?(nil)
                if let refreshed = try? await fetchSettings(trace: trace),
                   !Task.isCancelled, !disposed, callGeneration == generation {
                    settings = refreshed
                    onSettingsChanged?(refreshed)
                    if let reason = refreshed.unavailableReason {
                        fail(reason)
                        return
                    }
                }
            }
            if let apiError = error as? APIError, case .http(status: 404, _) = apiError,
               startupStep == .history || startupStep == .signaling {
                missingConversation = true
            }
            fail(error.localizedDescription)
        }
    }

    private func shouldInvalidateCachedSettings(for error: Error) -> Bool {
        if error is LiveVoiceProviderSwitchError {
            return true
        }
        if case let APIError.http(status, _) = error, status == 409 || status == 503 {
            return true
        }
        return false
    }

    private func applyConnectMetadata(_ metadata: LiveVoiceConnectMetadata, generation: UUID) {
        guard !disposed, callGeneration == generation, var current = settings else { return }
        var changed = false
        if current.provider != metadata.provider.rawValue {
            current.provider = metadata.provider.rawValue
            current.agent = metadata.provider == .claude ? "claude" : "openai"
            changed = true
        }
        if let voice = metadata.voice, !voice.isEmpty, current.voice != voice {
            current.voice = voice
            changed = true
        }
        if changed {
            settings = current
            onSettingsChanged?(current)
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
            guard pendingStartup.contains(.provider) else { return }
            // Ungate outbound microphone audio the instant the provider is ready.
            peer?.setMicrophoneGated(false)
            arbiter?.providerReady()
            recordTrace("provider_ready", LiveVoiceTraceDetail())
            markStartupReady(.provider)
        case let .turnStarted(role, userTurnID):
            recorder?.beginTurn(role: role, turnID: userTurnID)
            if role == "user" {
                if assistantSpeakingSince != nil {
                    bargeInStartedAt = .now
                    peer?.noteBargeInStarted()
                    recordTrace("barge_in_started", LiveVoiceTraceDetail(userTurnID: userTurnID))
                }
                arbiter?.userTurnStarted(turnID: userTurnID)
                admission?.begin(userTurnID)
            } else if role == "assistant" {
                assistantSpeakingSince = .now
                arbiter?.assistantTurnStarted(turnID: userTurnID)
            }
        case let .delegation(id, text, at, turnBased, userTurnID):
            admission?.delegate(LiveVoiceDelegation(id: id, text: text, at: at, turnBased: turnBased, userTurnID: userTurnID))
        case .transcript, .transcriptDone:
            guard let recorder, let message = recorder.accept(event) else {
                // Still advance arbiter turn state even when a turn finishes with empty text.
                if case let .transcriptDone(role, _, userTurnID) = event {
                    handleTurnFinished(role: role, userTurnID: userTurnID)
                }
                return
            }
            let isFinal: Bool
            let turnID: String?
            switch event {
            case let .transcriptDone(_, _, uid):
                isFinal = true
                turnID = uid
            case let .transcript(_, _, _, _, _, uid):
                isFinal = false
                turnID = uid
            default:
                isFinal = false
                turnID = nil
            }
            if !isFinal, message.role == "user" {
                arbiter?.noteCallerSpeech()
            }
            if seenTranscriptIDs.insert(message.id).inserted {
                recordTrace("transcript_started", LiveVoiceTraceDetail(eventID: message.id, detail: message.role))
            }
            if isFinal {
                recordTrace("transcript_final", LiveVoiceTraceDetail(eventID: message.id, detail: message.role))
                // Persist finalized transcripts only; partials stay in memory for live captions.
                try? outbox.enqueue([message], final: true)
                handleTurnFinished(role: message.role, userTurnID: turnID)
            }
            admission?.transcript(event, messageID: message.id)
            messages = recorder.lines
        }
    }

    private func handleTurnFinished(role: String, userTurnID: String?) {
        if role == "user" {
            arbiter?.userTurnEnded(turnID: userTurnID)
            if bargeInStartedAt != nil, assistantSpeakingSince == nil {
                recordBargeInOverlap(userTurnID: userTurnID)
            }
        } else if role == "assistant" {
            if bargeInStartedAt != nil {
                recordBargeInOverlap(userTurnID: userTurnID)
            }
            assistantSpeakingSince = nil
            arbiter?.assistantTurnEnded(turnID: userTurnID)
        }
    }

    private func recordBargeInOverlap(userTurnID: String?) {
        guard let started = bargeInStartedAt else { return }
        bargeInStartedAt = nil
        let hardwareOverlap = peer?.consumeBargeInOverlapMS()
        let elapsed = started.duration(to: .now)
        let turnOverlapMS = Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1e15
        let overlapMS = max(0, hardwareOverlap ?? turnOverlapMS)
        recordTrace(
            "barge_in_overlap",
            LiveVoiceTraceDetail(userTurnID: userTurnID, detail: "\(Int(overlapMS.rounded())) ms")
        )
    }

    private func flushUnfinalizedTranscripts() {
        guard let unfinalized = recorder?.drainUnfinalizedMessages(), !unfinalized.isEmpty else { return }
        try? outbox.enqueue(unfinalized, final: true)
    }

    private func markStartupReady(_ signal: StartupSignal) {
        guard phase == .connecting, pendingStartup.remove(signal) != nil, pendingStartup.isEmpty else { return }
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        phase = .listening
        taskStream?.start()
        updateActivity()
        flushDiagnosticsNow()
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
                arbiter?.submit(LiveVoiceArbiter.Item(
                    kind: .commentary,
                    key: "task:\(task.id)",
                    text: "Agent request accepted: \(ack)",
                    speak: false,
                    delegationID: task.delegationID,
                    sourceSeq: nil
                ))
                taskStream?.follow(task)
            } catch {
                guard !Task.isCancelled, !disposed, callGeneration == generation else { return }
                arbiter?.submit(LiveVoiceArbiter.Item(
                    kind: .taskResult,
                    key: "task:\(task.id)",
                    text: "Could not confirm agent input: \(error.localizedDescription)",
                    speak: true,
                    delegationID: task.delegationID,
                    sourceSeq: nil
                ))
                connectionError = error.localizedDescription
            }
        }
    }

    // MARK: - Networking & helpers

    private func fetchSettings(trace: LiveVoiceTrace? = nil) async throws -> LiveVoiceSettings {
        trace?("settings_started", LiveVoiceTraceDetail())
        let value: LiveVoiceSettings = try await client.getFast(
            "/v1/settings/voice",
            timeout: 6,
            onRetry: { error in
                Task { @MainActor in
                    trace?("settings_socket_retry", LiveVoiceTraceDetail(detail: error.localizedDescription))
                }
            },
            onResponse: { response in
                if let trace {
                    trace("settings_response", LiveVoiceTraceDetail())
                    traceVoiceServerTiming(response, trace: trace)
                }
            }
        )
        return await resolveAvailability(value)
    }

    private func resolveAvailability(_ settings: LiveVoiceSettings) async -> LiveVoiceSettings {
        var value = settings
        if value.provider == "claude", let index = value.providers.firstIndex(where: { $0.id == "claude" }) {
            do {
                let status: LiveVoiceRelayStatus = try await client.getFast("/v1/voice/claude/status", timeout: 6)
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
        initial: Bool,
        owner: @escaping @MainActor () -> LiveVoiceSession?
    ) async throws -> LiveVoiceContext.Snapshot {
        let path = "/v1/sessions/\(sessionID)/messages?turns=14"
        if initial {
            let snapshot: LiveVoiceSnapshot = try await client.get(path)
            try Task.checkCancellation()
            owner()?.publishInitialHistory(snapshot.history)
            return snapshot.context
        }
        return try await client.get(path)
    }

    private func publishInitialHistory(_ history: ThreadDetail?) {
        guard phase == .connecting || phase == .listening, var history else { return }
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

    private func recordTrace(
        _ stage: String, _ detail: LiveVoiceTraceDetail, at instant: ContinuousClock.Instant = .now
    ) {
        guard let callID = recorder?.callID else { return }
        let elapsed = startedAt.duration(to: instant)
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
        if phase != .connecting, diagnosticFlushTask == nil {
            diagnosticFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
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
        arbiter?.transportClosed()
        arbiter = nil
        taskStream?.stop()
        taskStream = nil
        cancelEventSubscriptions()
        signaling?.dispose()
        signaling = nil
        if let release = peer?.close() {
            audioRelease = Task { @MainActor [lease = idleTimerLease] in
                await release.value
                lease?.invalidate()
            }
        } else {
            idleTimerLease?.invalidate()
        }
        peer = nil
        idleTimerLease = nil
        recorder = nil
        admission = nil
        assistantSpeakingSince = nil
        bargeInStartedAt = nil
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
