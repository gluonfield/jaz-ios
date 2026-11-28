import ActivityKit
import AVFAudio
import Foundation
import Observation
import UIKit

/// Owns the active live voice call across the Dynamic Island and `VoiceModeView`
/// so "Talk to Jaz" can start and run completely in the background without opening Jaz.
@MainActor
@Observable
final class LiveVoiceStore {
    struct ActiveCall: Identifiable {
        let id = UUID()
        let sessionID: String
        let bot: VoiceBot?
        let voice: LiveVoiceSession
        let repositoryID: ObjectIdentifier
        let cachedHistory: [LiveVoiceChatLine]?
        let isPrimaryShortcut: Bool

        var history: [LiveVoiceChatLine] {
            if let cachedHistory { return cachedHistory }
            guard let snapshot = voice.initialHistory else { return [] }
            return bot == nil
                ? LiveVoiceChatLine.threadHistory(messages: snapshot.messages ?? [])
                : LiveVoiceChatLine.botHistory(messages: snapshot.messages ?? [], events: snapshot.events ?? [])
        }
    }

    private(set) var activeCall: ActiveCall?
    var error: String?

    @ObservationIgnored private let connection: ConnectionStore
    @ObservationIgnored private let navigation: NavigationStore
    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored private let system: SystemIntegrationStore
    @ObservationIgnored private let listeners: IdleTimerGuard
    @ObservationIgnored private let makeTransport: (@MainActor () -> any LiveVoicePeerTransport)?
    @ObservationIgnored private let requestRecordPermission: (@MainActor () async -> Bool)?
    @ObservationIgnored private let microphoneUndecided: @MainActor () -> Bool
    @ObservationIgnored private let appActive: @MainActor () -> Bool
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var opening: CheckedContinuation<Void, any Error>?

    init(
        connection: ConnectionStore,
        navigation: NavigationStore,
        sessions: SessionStore,
        system: SystemIntegrationStore,
        listeners: IdleTimerGuard? = nil,
        makeTransport: (@MainActor () -> any LiveVoicePeerTransport)? = nil,
        requestRecordPermission: (@MainActor () async -> Bool)? = nil,
        microphoneUndecided: (@MainActor () -> Bool)? = nil,
        appActive: (@MainActor () -> Bool)? = nil,
        cleanStaleActivities: Bool = true
    ) {
        self.connection = connection
        self.navigation = navigation
        self.sessions = sessions
        self.system = system
        self.listeners = listeners ?? .shared
        self.makeTransport = makeTransport
        self.requestRecordPermission = requestRecordPermission
        self.microphoneUndecided = microphoneUndecided ?? {
            AVAudioApplication.shared.recordPermission == .undetermined
        }
        self.appActive = appActive ?? {
            UIApplication.shared.applicationState == .active
        }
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

    /// Starts live voice with the primary bot from a shortcut, Action Button, or
    /// Control Center button. Runs in the background in the Dynamic Island; opens
    /// Jaz only when microphone permission is undecided or iOS refuses background capture.
    func startPrimaryBot(foreground: () async throws -> Void = {}) async throws {
        if let active = activeCall, active.voice.phase == .connecting || active.voice.phase == .listening {
            if active.isPrimaryShortcut {
                return
            }
            throw ShortcutBotError.dictationAlreadyOpen
        }
        guard !listeners.isIdleTimerDisabled else {
            throw ShortcutBotError.dictationAlreadyOpen
        }

        if microphoneUndecided() {
            try await foreground()
        }

        do {
            try await startBackgroundPrimaryCall()
        } catch let ShortcutBotError.voiceFailed(refusal) where !appActive() {
            do {
                try await foreground()
            } catch {
                throw ShortcutBotError.voiceFailed(refusal)
            }
            // Retry now that Jaz is foregrounded, and reveal the live voice screen.
            try await startBackgroundPrimaryCall(openScreen: true)
            error = "Jaz opened because voice could not start in the background. \(refusal)"
        }
    }

    /// Starts or attaches to a call for `VoiceModeView`.
    func attachOrStart(
        sessionID: String,
        bot: VoiceBot?,
        repository: RemoteSessionRepository,
        cachedHistory: [LiveVoiceChatLine]?,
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
        watcher?.cancel()
        watcher = nil
        opening?.resume(throwing: CancellationError())
        opening = nil
        activeCall?.voice.dispose()
        activeCall = nil
    }

    func clearIfFinished(_ callID: UUID) {
        guard let active = activeCall, active.id == callID else { return }
        if active.voice.phase == .off || active.voice.phase == .error {
            watcher?.cancel()
            watcher = nil
            active.voice.dispose()
            activeCall = nil
        }
    }

    // MARK: - Background call lifecycle

    private func startBackgroundPrimaryCall(openScreen: Bool = false) async throws {
        guard let repository = await connection.restoredRepository() else {
            try Task.checkCancellation()
            throw APIError.missingRepository
        }
        guard let local = repository as? RemoteSessionRepository else {
            throw ShortcutBotError.voiceFailed("Voice mode requires a local Jaz server.")
        }
        let bot: VoiceBot?
        do {
            bot = try await connection.primaryBotForVoice(from: repository)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ShortcutBotError.voiceFailed(error.localizedDescription)
        }
        guard let bot else {
            throw ShortcutBotError.noPrimaryBot
        }
        try Task.checkCancellation()
        guard connection.repository === repository else {
            throw ShortcutBotError.connectionChanged
        }

        let call = createCall(
            sessionID: bot.id,
            bot: bot,
            repository: local,
            cachedHistory: nil,
            isPrimaryShortcut: true
        )

        do {
            try call.voice.activity.start(sessionID: bot.id)
        } catch where !appActive() {
            call.voice.dispose()
            throw ShortcutBotError.voiceFailed("The Live Activity could not start: \(SystemErrorText.describing(error))")
        } catch {
            // In foreground, the call still opens even if Live Activities are disabled.
        }

        do {
            try call.voice.start(prepareAudioSynchronously: true)
        } catch {
            call.voice.dispose()
            throw ShortcutBotError.voiceFailed(error.localizedDescription)
        }

        error = nil
        activeCall = call
        if openScreen {
            navigation.openPrimaryVoice(botID: bot.id)
        }

        watcher?.cancel()
        watcher = Task { @MainActor [weak self, voice = call.voice, callID = call.id, repository, bot] in
            for await phase in Observations({ voice.phase }) {
                guard !Task.isCancelled, let self else { return }
                self.handlePhaseChange(phase, for: callID, voice: voice, repository: repository, bot: bot)
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if call.voice.phase == .listening {
                    continuation.resume()
                } else if call.voice.phase == .error || call.voice.phase == .off {
                    let message = call.voice.error.isEmpty ? "Voice could not connect." : call.voice.error
                    continuation.resume(throwing: ShortcutBotError.voiceFailed(message))
                } else {
                    opening = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.endActiveCall()
            }
        }
    }

    private func handlePhaseChange(
        _ phase: LiveVoiceSession.Phase,
        for callID: UUID,
        voice: LiveVoiceSession,
        repository: any SessionRepository,
        bot: VoiceBot
    ) {
        guard activeCall?.id == callID else { return }
        switch phase {
        case .listening:
            opening?.resume()
            opening = nil
        case .error:
            if voice.missingConversation,
               connection.repository === repository,
               connection.cachedPrimaryVoiceBot?.id == bot.id {
                connection.rememberPrimaryVoiceBot(nil, from: repository)
            }
            let message = voice.error.isEmpty ? "Voice could not connect." : voice.error
            let pending = opening
            opening = nil
            if let pending {
                watcher?.cancel()
                watcher = nil
                voice.dispose()
                activeCall = nil
                pending.resume(throwing: ShortcutBotError.voiceFailed(message))
            } else if navigation.primaryVoice == nil {
                watcher?.cancel()
                watcher = nil
                voice.dispose()
                activeCall = nil
            }
        case .off:
            let pending = opening
            opening = nil
            watcher?.cancel()
            watcher = nil
            voice.dispose()
            activeCall = nil
            pending?.resume(throwing: CancellationError())
        case .connecting, .ending:
            break
        }
    }

    private func createCall(
        sessionID: String,
        bot: VoiceBot?,
        repository: RemoteSessionRepository,
        cachedHistory: [LiveVoiceChatLine]?,
        isPrimaryShortcut: Bool
    ) -> ActiveCall {
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: sessionID,
            idleTimerGuard: listeners,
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
            cachedHistory: cachedHistory,
            isPrimaryShortcut: isPrimaryShortcut
        )
    }
}
