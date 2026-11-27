import AVFAudio
import Foundation
import Observation

/// One dictation to a bot that belongs to no screen: Start Dictation opens the
/// microphone outside Jaz, a Live Activity shows it, and the bot's chat picks
/// the same recording up to stop or send it.
@MainActor
@Observable
final class BotDictationStore {
    struct Recording {
        let destination: ShortcutBotDestination
        /// When the microphone opened; nil while the recording prepares.
        var startedAt: Date?
    }

    /// What the speech becomes once it is transcribed.
    enum Ending {
        case draft
        case send
    }

    private(set) var recording: Recording?
    private(set) var ending: Ending?
    var error: String?
    let dictation: ComposerDictation

    @ObservationIgnored private let connection: ConnectionStore
    @ObservationIgnored private let navigation: NavigationStore
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let toasts: ToastStore
    @ObservationIgnored private let listeners: IdleTimerGuard
    @ObservationIgnored private let backgroundTasks: ComposerDictationBackgroundTaskHandler
    @ObservationIgnored private let foregroundNeeded: @MainActor () -> Bool
    @ObservationIgnored private let activity = DictationActivityController()
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var opening: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var chat: ((String) -> Void)?
    @ObservationIgnored private var delivery: Task<Void, Never>?

    init(
        connection: ConnectionStore,
        navigation: NavigationStore,
        preferences: AppPreferences,
        toasts: ToastStore,
        dictation: ComposerDictation? = nil,
        listeners: IdleTimerGuard? = nil,
        backgroundTasks: ComposerDictationBackgroundTaskHandler? = nil,
        foregroundNeeded: (@MainActor () -> Bool)? = nil
    ) {
        self.connection = connection
        self.navigation = navigation
        self.preferences = preferences
        self.toasts = toasts
        self.dictation = dictation ?? ComposerDictation()
        self.listeners = listeners ?? .shared
        self.backgroundTasks = backgroundTasks ?? .live
        self.foregroundNeeded = foregroundNeeded ?? {
            AVAudioApplication.shared.recordPermission == .undetermined
        }
        ControlDictationIntent.handler = { [weak self] command in
            switch command {
            case .stop: self?.stop()
            case .send: self?.send()
            }
        }
    }

    /// Recording outside Jaz needs a microphone already allowed and a Live
    /// Activity; without either, Start Dictation opens the app first.
    var needsForeground: Bool {
        foregroundNeeded() || !activity.isEnabled
    }

    /// Whether this chat's composer shows the recording.
    func records(inChat sessionID: String) -> Bool {
        guard let destination = recording?.destination else { return false }
        return destination.botID == sessionID && opensInChat(destination)
    }

    /// Opens the microphone and returns once it listens, or throws why it cannot.
    func start(_ destination: ShortcutBotDestination) async throws {
        // Dictation and live voice each hold a lease while the microphone is theirs.
        guard recording == nil, !listeners.isIdleTimerDisabled else {
            throw ShortcutBotError.dictationAlreadyOpen
        }
        recording = Recording(destination: destination)
        error = nil
        reveal()
        activity.start(botName: destination.name, avatar: connection.shortcutBotImage(for: destination))
        dictation.start { [weak self] transcript in
            self?.transcribed(transcript)
        }
        watcher = Task { [weak self, dictation] in
            for await phase in Observations({ dictation.phase }) {
                guard !Task.isCancelled, let self, self.follow(phase) else { return }
            }
        }
        try await withCheckedThrowingContinuation { opening = $0 }
    }

    /// Takes the Live Activity's link, which opens the chat that is recording.
    func open(_ url: URL) -> Bool {
        guard url == DictationActivity.url else { return false }
        reveal()
        return true
    }

    /// Shows the recording: the bot's chat, or a sheet for a bot in another workspace.
    func reveal() {
        guard let destination = recording?.destination else { return }
        if opensInChat(destination) {
            navigation.showBot(destination.botID)
        } else {
            navigation.shortcutDictation = destination
        }
    }

    /// Ends the recording and keeps what was said as the bot's draft.
    func stop() {
        finish(.draft)
    }

    /// Ends the recording and sends what was said. The open chat sends it as
    /// a typed message; anywhere else it goes straight to the bot.
    func send(via chat: ((String) -> Void)? = nil) {
        finish(.send, chat: chat)
    }

    func cancel() {
        guard recording != nil, delivery == nil else { return }
        dictation.cancel()
        dictation.error = nil
        close()
    }

    private func finish(_ ending: Ending, chat: ((String) -> Void)? = nil) {
        guard recording != nil, self.ending == nil else { return }
        switch dictation.phase {
        case .recording:
            self.ending = ending
            self.chat = chat
            dictation.finish()
        case .starting, .downloading:
            // Nothing was said yet.
            cancel()
        case .transcribing, nil:
            break
        }
    }

    /// Returns false once the recording is over.
    private func follow(_ phase: ComposerDictation.Phase?) -> Bool {
        guard recording != nil else { return false }
        switch phase {
        case .starting:
            return true
        case .downloading:
            opened()
            return true
        case .recording:
            if recording?.startedAt == nil {
                let now = Date.now
                recording?.startedAt = now
                activity.microphoneOpened(at: now)
            }
            opened()
            return true
        case .transcribing:
            activity.end()
            return true
        case nil:
            // A transcript on its way to the bot ends the recording itself.
            guard delivery == nil else { return false }
            let failure = dictation.error
            dictation.error = nil
            if opening == nil {
                error = failure
            }
            close(openingFailure: ShortcutBotError.dictationFailed(failure ?? "Dictation could not start."))
            return false
        }
    }

    private func opened() {
        opening?.resume()
        opening = nil
    }

    private func transcribed(_ transcript: String) {
        guard let destination = recording?.destination else { return }
        guard ending == .send else {
            keep(transcript, for: destination)
            close()
            return
        }
        if let chat {
            close()
            chat(transcript)
            return
        }
        activity.end()
        let task = backgroundTasks.begin("DictationSend") {}
        delivery = Task {
            do {
                try await connection.sendShortcutMessage(transcript, to: destination)
                toasts.show("Sent to \(destination.name).", style: .success)
                if navigation.shortcutDictation?.id == destination.id {
                    navigation.shortcutDictation = nil
                }
            } catch {
                keep(transcript, for: destination)
                self.error = "\(error.localizedDescription) Your message is saved as a draft."
            }
            close()
            backgroundTasks.end(task)
        }
    }

    private func keep(_ transcript: String, for destination: ShortcutBotDestination) {
        var draft = preferences.composerDraft(for: destination.botID)
        draft.text = ComposerDictation.inserting(transcript, into: draft.text)
        preferences.setDraft(draft, for: destination.botID)
    }

    private func close(openingFailure: any Error = CancellationError()) {
        watcher?.cancel()
        watcher = nil
        opening?.resume(throwing: openingFailure)
        opening = nil
        recording = nil
        ending = nil
        chat = nil
        delivery = nil
        activity.end()
    }

    private func opensInChat(_ destination: ShortcutBotDestination) -> Bool {
        destination.workspace.url == connection.baseURL
    }
}
