import ActivityKit
import AVFAudio
import Foundation
import Observation

/// Owns the active live voice call shared by `VoiceModeView` and the Dynamic Island.
@MainActor
@Observable
final class LiveVoiceStore {
    struct ActiveCall: Identifiable {
        let id = UUID()
        let sessionID: String
        let bot: VoiceBot?
        let voice: LiveVoiceSession
        let repositoryID: ObjectIdentifier
        let isPrimaryShortcut: Bool

        var history: [LiveVoiceChatLine] {
            guard let history = voice.initialHistory else { return [] }
            return bot == nil
                ? LiveVoiceChatLine.threadHistory(messages: history.messages)
                : LiveVoiceChatLine.botHistory(messages: history.messages, events: history.events)
        }
    }

    private(set) var activeCall: ActiveCall?

    @ObservationIgnored private let connection: ConnectionStore
    @ObservationIgnored private let navigation: NavigationStore
    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored private let system: SystemIntegrationStore
    @ObservationIgnored private let makeTransport: (@MainActor () -> any LiveVoicePeerTransport)?
    @ObservationIgnored private let requestRecordPermission: (@MainActor () async -> Bool)?
    @ObservationIgnored private let hasRecordPermission: @MainActor () -> Bool
    @ObservationIgnored private var startingPrimaryCall = false

    init(
        connection: ConnectionStore,
        navigation: NavigationStore,
        sessions: SessionStore,
        system: SystemIntegrationStore,
        makeTransport: (@MainActor () -> any LiveVoicePeerTransport)? = nil,
        requestRecordPermission: (@MainActor () async -> Bool)? = nil,
        hasRecordPermission: @escaping @MainActor () -> Bool = { AVAudioApplication.shared.recordPermission == .granted },
        cleanStaleActivities: Bool = true
    ) {
        self.connection = connection
        self.navigation = navigation
        self.sessions = sessions
        self.system = system
        self.makeTransport = makeTransport
        self.requestRecordPermission = requestRecordPermission
        self.hasRecordPermission = hasRecordPermission
        if cleanStaleActivities {
            // A voice call ends with the app, so any leftover activity from a
            // previous launch is stale.
            for stale in Activity<ConversationActivity>.activities {
                Task {
                    await stale.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    /// Keep the recording intent alive through negotiation and the first microphone packets.
    func startPrimaryBot(intentStartedAt: ContinuousClock.Instant = .now) async throws {
        if let call = activeCall, call.isPrimaryShortcut, call.voice.phase == .listening {
            return
        }
        guard !startingPrimaryCall, !IdleTimerGuard.shared.isIdleTimerDisabled else {
            throw ShortcutBotError.dictationAlreadyOpen
        }
        startingPrimaryCall = true
        defer { startingPrimaryCall = false }

        guard let repository = await connection.restoredRepository() else {
            try Task.checkCancellation()
            throw APIError.missingRepository
        }
        if repository is CloudSessionRepository {
            await connection.resolveCloudCapabilities()
            if connection.capabilities == nil {
                await connection.refreshCapabilities()
            }
        }
        try Task.checkCancellation()
        guard connection.repository === repository else {
            throw CancellationError()
        }
        let backend = try connection.liveVoiceBackend(for: repository).get()
        guard let bot = try await connection.primaryBotForVoice(from: repository) else {
            throw ShortcutBotError.noPrimaryBot
        }
        try Task.checkCancellation()
        guard !IdleTimerGuard.shared.isIdleTimerDisabled else {
            throw ShortcutBotError.dictationAlreadyOpen
        }

        endActiveCall()
        let call = createCall(
            sessionID: bot.id,
            bot: bot,
            repository: repository,
            backend: backend,
            cachedHistory: nil,
            isPrimaryShortcut: true
        )
        activeCall = call
        do {
            try await call.voice.startFromShortcut(
                hasRecordPermission: hasRecordPermission(), intentStartedAt: intentStartedAt
            )
        } catch {
            if call.voice.missingConversation, connection.cachedPrimaryVoiceBot?.id == bot.id {
                connection.rememberPrimaryVoiceBot(nil, from: repository)
            }
            endCall(call.id)
            throw error
        }
    }

    /// Starts or attaches to a call for `VoiceModeView`.
    func attachOrStart(
        sessionID: String,
        bot: VoiceBot?,
        repository: any SessionRepository,
        backend: LiveVoiceBackend,
        cachedHistory: ThreadDetail?,
        isPrimaryShortcut: Bool
    ) -> ActiveCall {
        if let existing = activeCall,
           existing.sessionID == sessionID,
           existing.repositoryID == ObjectIdentifier(repository),
           existing.voice.phase == .connecting || existing.voice.phase == .listening {
            return existing
        }
        endActiveCall()
        let call = createCall(
            sessionID: sessionID,
            bot: bot,
            repository: repository,
            backend: backend,
            cachedHistory: cachedHistory,
            isPrimaryShortcut: isPrimaryShortcut
        )
        activeCall = call
        call.voice.start()
        return call
    }

    /// Handles a tap on the voice Dynamic Island / Lock Screen Live Activity by
    /// revealing the already-running call without starting a second connection.
    func open(_ url: URL) -> Bool {
        guard let active = activeCall,
              active.voice.phase == .connecting || active.voice.phase == .listening,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "jaz",
              let host = components.host?.lowercased(),
              host == "bots" || host == "sessions" || host == "assistant",
              components.queryItems?.contains(where: { ($0.name == "voice" && $0.value == "1") || ($0.name == "mode" && $0.value == "voice") }) == true
        else { return false }

        if let installation = components.queryItems?.first(where: { $0.name == "installation" })?.value,
           !installation.isEmpty,
           installation != system.currentInstallationID {
            return false
        }

        let targetID = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if host == "assistant" || targetID == active.sessionID {
            if active.isPrimaryShortcut {
                navigation.openPrimaryVoice(botID: active.sessionID)
            } else if active.bot != nil {
                navigation.showBot(active.sessionID, voice: true)
            } else {
                navigation.selectSession(active.sessionID, voice: true)
            }
            return true
        }
        return false
    }

    func endActiveCall() {
        activeCall?.voice.dispose()
        activeCall = nil
    }

    func endCall(_ callID: UUID) {
        guard activeCall?.id == callID else { return }
        endActiveCall()
    }

    func clearIfFinished(_ callID: UUID) {
        guard let active = activeCall, active.id == callID else { return }
        if active.voice.phase == .off || active.voice.phase == .error {
            endActiveCall()
        }
    }

    private func createCall(
        sessionID: String,
        bot: VoiceBot?,
        repository: any SessionRepository,
        backend: LiveVoiceBackend,
        cachedHistory: ThreadDetail?,
        isPrimaryShortcut: Bool
    ) -> ActiveCall {
        let voice = LiveVoiceSession(
            client: backend.client,
            sessionID: sessionID,
            endpoints: backend.endpoints,
            botName: bot?.name,
            cachedHistory: cachedHistory,
            cachedSettings: connection.cachedVoiceSettings,
            serverBotContextHint: connection.supportsServerBotContext,
            onSettingsChanged: { [weak self] updated in
                self?.connection.rememberVoiceSettings(updated, from: repository)
            },
            makeTransport: makeTransport,
            requestRecordPermission: requestRecordPermission
        )
        let detail = sessions.details[sessionID]
        let conversation = detail?.session
        voice.activity.title = bot?.name ?? conversation?.title ?? conversation?.slug ?? "Jaz"
        voice.activity.kind = bot == nil ? "chat" : "bot"
        voice.activity.avatars = bot.map { [$0.avatar] } ?? []
        voice.activity.installationID = system.currentInstallationID
        return ActiveCall(
            sessionID: sessionID,
            bot: bot,
            voice: voice,
            repositoryID: ObjectIdentifier(repository),
            isPrimaryShortcut: isPrimaryShortcut
        )
    }
}
