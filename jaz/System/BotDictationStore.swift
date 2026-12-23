import AVFAudio
import Foundation
import Observation
import UIKit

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
        /// Send ended it: the words go to the bot instead of its draft.
        var sending = false
    }

    private(set) var recording: Recording?
    var error: String?
    let recorder: ComposerDictation

    @ObservationIgnored private let connection: ConnectionStore
    @ObservationIgnored private let navigation: NavigationStore
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let toasts: ToastStore
    @ObservationIgnored private let listeners: IdleTimerGuard
    @ObservationIgnored private let backgroundTasks: ComposerDictationBackgroundTaskHandler
    @ObservationIgnored private let hasRecordPermission: @MainActor () -> Bool
    @ObservationIgnored private let appActive: @MainActor () -> Bool
    @ObservationIgnored private lazy var activity = DictationActivityController { [weak self] in
        self?.stop()
    }
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var opening: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var chat: ((String) -> Void)?
    @ObservationIgnored private var delivery: Task<Void, Never>?

    init(
        connection: ConnectionStore,
        navigation: NavigationStore,
        preferences: AppPreferences,
        toasts: ToastStore,
        recorder: ComposerDictation? = nil,
        listeners: IdleTimerGuard? = nil,
        backgroundTasks: ComposerDictationBackgroundTaskHandler? = nil,
        hasRecordPermission: (@MainActor () -> Bool)? = nil,
        appActive: (@MainActor () -> Bool)? = nil
    ) {
        self.connection = connection
        self.navigation = navigation
        self.preferences = preferences
        self.toasts = toasts
        self.recorder = recorder ?? ComposerDictation()
        self.listeners = listeners ?? .shared
        self.backgroundTasks = backgroundTasks ?? .live
        self.hasRecordPermission = hasRecordPermission ?? {
            AVAudioApplication.shared.recordPermission == .granted
        }
        self.appActive = appActive ?? {
            UIApplication.shared.applicationState == .active
        }
        ControlDictationIntent.handler = { [weak self] command in
            switch command {
            case .stop: self?.stop()
            case .send: self?.send()
            }
        }
    }

    /// Whether this chat's composer shows the recording.
    func records(inChat sessionID: String) -> Bool {
        guard let destination = recording?.destination else { return false }
        return destination.botID == sessionID && opensInChat(destination)
    }

    /// Opens the microphone strictly in place (in the background when started from
    /// an Action Button / Shortcut, or in-app when started from `ShortcutDictationView`)
    /// and returns once it listens. Never forces Jaz open on success or failure;
    /// background failures surface in the Live Activity and throw to the caller.
    func start(_ destination: ShortcutBotDestination) async throws {
        // Dictation and live voice each hold a lease while the microphone is theirs.
        guard recording == nil, !listeners.isIdleTimerDisabled else {
            throw ShortcutBotError.dictationAlreadyOpen
        }
        let inBackground = !appActive()
        do {
            try activity.start(botName: destination.name, avatars: connection.shortcutBotAvatars(for: destination))
        } catch where inBackground {
            // iOS records outside Jaz only behind a Live Activity.
            throw ShortcutBotError.dictationFailed("The Live Activity could not start: \(SystemErrorText.describing(error))")
        } catch {
            // In Jaz the recording shows in the chat and needs no activity.
        }
        if inBackground, !hasRecordPermission() {
            let refusal = "Allow Jaz to use the microphone in iPhone Settings."
            activity.fail(refusal)
            await activity.waitForFailurePresentation()
            throw ShortcutBotError.dictationFailed(refusal)
        }
        recording = Recording(destination: destination)
        error = nil
        recorder.startWithDisposition { [weak self] transcript, disposition in
            self?.transcribed(transcript, disposition: disposition)
        }
        watcher = Task { [weak self, recorder] in
            for await phase in Observations({ recorder.phase }) {
                guard !Task.isCancelled, let self else { return }
                self.follow(phase)
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { opening = $0 }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel()
                }
            }
        } catch {
            await activity.waitForFailurePresentation()
            throw error
        }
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
        finish()
    }

    /// Ends the recording and sends what was said. The open chat sends it as
    /// a typed message; anywhere else it goes straight to the bot.
    func send(via chat: ((String) -> Void)? = nil) {
        finish(sending: true, chat: chat)
    }

    func cancel() {
        guard recording != nil, delivery == nil else { return }
        recorder.cancel()
        recorder.error = nil
        close()
    }

    private func finish(sending: Bool = false, chat: ((String) -> Void)? = nil) {
        guard recording != nil else { return }
        switch recorder.phase {
        case .recording:
            recording?.sending = sending
            self.chat = chat
            if sending { recorder.finishAndSend() } else { recorder.finish() }
        case .starting, .downloading:
            // Nothing was said yet.
            cancel()
        case .transcribing, nil:
            break
        }
    }

    private func follow(_ phase: ComposerDictation.Phase?) {
        switch phase {
        case .starting:
            break
        case .downloading:
            opened()
        case .recording:
            if recording?.startedAt == nil {
                let now = Date.now
                recording?.startedAt = now
                activity.microphoneOpened(at: now)
            }
            opened()
        case .transcribing:
            activity.end()
        case nil:
            // A transcript on its way to the bot ends the recording itself.
            guard delivery == nil else { return }
            let failure = recorder.error
            recorder.error = nil
            let inBackground = !appActive()
            if opening != nil {
                let refusal = failure ?? "Dictation could not start."
                close(
                    openingFailure: ShortcutBotError.dictationFailed(refusal),
                    activityFailure: inBackground ? refusal : nil
                )
            } else if inBackground, let failure {
                close(activityFailure: failure)
            } else {
                error = failure
                close()
            }
        }
    }

    private func opened() {
        if opening != nil {
            reveal()
        }
        opening?.resume()
        opening = nil
    }

    private func transcribed(_ transcript: String, disposition: ComposerDictation.Disposition) {
        guard let recording else { return }
        let destination = recording.destination
        guard disposition == .send else {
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

    private func close(openingFailure: any Error = CancellationError(), activityFailure: String? = nil) {
        watcher?.cancel()
        watcher = nil
        opening?.resume(throwing: openingFailure)
        opening = nil
        recording = nil
        chat = nil
        delivery = nil
        if let activityFailure {
            activity.fail(activityFailure)
        } else {
            activity.end()
        }
    }

    private func opensInChat(_ destination: ShortcutBotDestination) -> Bool {
        destination.workspace.url == connection.baseURL
    }
}
