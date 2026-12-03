import ActivityKit
import OSLog
import UIKit

@MainActor
final class VoiceActivityController {
    struct Handle {
        let id: String
        let initialState: ConversationActivity.ContentState
        let update: (ActivityContent<ConversationActivity.ContentState>, AlertConfiguration?) async -> Void
        let end: (ActivityContent<ConversationActivity.ContentState>?, ActivityUIDismissalPolicy) async -> Void
        let observeDismissal: (@escaping @MainActor () -> Void) -> Task<Void, Never>?
    }

    static let connectingAlertSoundName = "VoiceConnectingSilent.caf"
    static let defaultConnectingRefreshInterval: Duration = .milliseconds(2800)

    private let onCommand: (VoiceActivityCommand) -> Void
    private let onDismissed: () -> Void
    private let requestActivity: (ConversationActivity, ConversationActivity.ContentState) throws -> Handle
    private let connectingRefreshInterval: Duration
    private let notificationDelivery: SystemNotificationDelivery
    private let logger = Logger(subsystem: "jazresearch.jaz", category: "VoiceActivity")
    private var handle: Handle?
    private var lastUpdate: (state: ConversationActivity.ContentState, task: Task<Void, Never>)?
    private var connectingPresentation: Task<Void, Never>?
    private var stateWatcher: Task<Void, Never>?
    private var failurePresentation: Task<Void, Never>?
    /// When the call first listened; the activity counts up from here.
    private var listeningSince: Date?
    var title = "Jaz"
    var kind = "chat"
    var installationID = ""
    /// A bot's face; a chat has none.
    var avatars: [BotAvatar] = []

    init(
        onCommand: @escaping (VoiceActivityCommand) -> Void,
        onDismissed: @escaping () -> Void,
        connectingRefreshInterval: Duration = VoiceActivityController.defaultConnectingRefreshInterval,
        notificationDelivery: SystemNotificationDelivery = .current,
        requestActivity: ((ConversationActivity, ConversationActivity.ContentState) throws -> Handle)? = nil
    ) {
        self.onCommand = onCommand
        self.onDismissed = onDismissed
        self.connectingRefreshInterval = connectingRefreshInterval
        self.notificationDelivery = notificationDelivery
        self.requestActivity = requestActivity ?? Self.liveActivityRequest
    }

    func start(sessionID: String) throws {
        failurePresentation = nil
        cancelConnectingPresentation()
        let attributes = ConversationActivity(
            conversationID: sessionID, title: title, kind: kind,
            installationID: installationID, avatar: ActivityAvatar.save(avatars)
        )
        let state = Self.contentState(phase: .connecting, muted: false, working: false, startedAt: nil)
            ?? ConversationActivity.ContentState(status: .connecting, detail: "Connecting")
        let started = try requestActivity(attributes, state)
        handle = started
        ControlJazVoiceIntent.setHandler(for: started.id, onCommand)
        stateWatcher = started.observeDismissal { [weak self] in
            self?.onDismissed()
        }
        startConnectingPresentation(for: started, title: title, state: state)
    }

    func update(phase: LiveVoiceSession.Phase, muted: Bool, working: Bool, reconnecting: Bool = false) {
        if phase != .connecting {
            cancelConnectingPresentation()
        }
        if phase == .listening && listeningSince == nil {
            listeningSince = .now
            if UIApplication.shared.applicationState == .active {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        guard let state = Self.contentState(
            phase: phase,
            muted: muted,
            working: working,
            reconnecting: reconnecting,
            startedAt: listeningSince
        ), state.status != .connecting else { return }
        guard let handle, (lastUpdate?.state ?? handle.initialState) != state else { return }
        enqueueUpdate(on: handle, state: state, alert: nil)
    }

    func fail(_ reason: String) {
        logger.error("Talk to Jaz failed")
        guard let (current, previous) = detachActivity() else { return }
        let message = String(decoding: reason.utf8.prefix(512), as: UTF8.self)
        let state = ConversationActivity.ContentState(status: .error, detail: message)
        let content = ActivityContent(state: state, staleDate: nil)
        let time = BackgroundTime(name: "Show Jaz voice error")
        let alert = Self.failureAlert(message: message, delivery: notificationDelivery)
        failurePresentation = Task {
            await previous?.value
            await current.update(content, alert)
            // ActivityKit removes ended activities from the island immediately.
            Task {
                defer { time.end() }
                try? await Task.sleep(for: .seconds(5))
                await current.end(content, .after(.now + 60))
            }
        }
    }

    static func contentState(
        phase: LiveVoiceSession.Phase,
        muted: Bool,
        working: Bool,
        reconnecting: Bool = false,
        startedAt: Date?
    ) -> ConversationActivity.ContentState? {
        switch phase {
        case .off, .error:
            return nil
        case .connecting:
            return .init(status: .connecting, detail: "Connecting", startedAt: nil)
        case .listening where muted:
            return .init(status: .muted, detail: "Muted", startedAt: startedAt)
        case .listening where reconnecting:
            return .init(status: .reconnecting, detail: "Reconnecting", startedAt: startedAt)
        case .listening where working:
            return .init(status: .working, detail: "Working", startedAt: startedAt)
        case .listening:
            return .init(status: .listening, detail: "Listening", startedAt: startedAt)
        case .ending:
            return .init(status: .ending, detail: "Ending", startedAt: startedAt)
        }
    }

    /// Silent alert update that keeps the expanded "Connecting" Dynamic Island
    /// banner visible until the ready chime plays and the session enters `.listening`.
    static func connectingAlert(
        title: String,
        delivery: SystemNotificationDelivery = .current
    ) -> AlertConfiguration? {
        guard delivery == .standard else { return nil }
        return AlertConfiguration(
            title: "\(title)",
            body: "Connecting",
            sound: .named(Self.connectingAlertSoundName)
        )
    }

    static func failureAlert(
        message: String,
        delivery: SystemNotificationDelivery = .current
    ) -> AlertConfiguration? {
        guard delivery == .standard else { return nil }
        return AlertConfiguration(title: "Talk to Jaz", body: "\(message)", sound: .default)
    }

    func waitForFailurePresentation() async {
        await failurePresentation?.value
    }

    func end() {
        guard let (current, previous) = detachActivity() else { return }
        Task {
            await previous?.value
            await current.end(nil, .immediate)
        }
    }

    private func startConnectingPresentation(
        for started: Handle,
        title: String,
        state: ConversationActivity.ContentState
    ) {
        guard let alert = Self.connectingAlert(title: title, delivery: notificationDelivery) else { return }
        let interval = connectingRefreshInterval
        connectingPresentation = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.handle?.id == started.id, self.listeningSince == nil else {
                    return
                }
                self.enqueueUpdate(on: started, state: state, alert: alert)
            }
        }
    }

    private func enqueueUpdate(
        on target: Handle,
        state: ConversationActivity.ContentState,
        alert: AlertConfiguration?
    ) {
        let previous = lastUpdate?.task
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await target.update(ActivityContent(state: state, staleDate: nil), alert)
        }
        lastUpdate = (state, task)
    }

    private func cancelConnectingPresentation() {
        connectingPresentation?.cancel()
        connectingPresentation = nil
    }

    private func detachActivity() -> (Handle, Task<Void, Never>?)? {
        cancelConnectingPresentation()
        listeningSince = nil
        guard let current = handle else { return nil }
        handle = nil
        ControlJazVoiceIntent.setHandler(for: current.id, nil)
        stateWatcher?.cancel()
        stateWatcher = nil
        let previous = lastUpdate?.task
        previous?.cancel()
        lastUpdate = nil
        return (current, previous)
    }

    private static func liveActivityRequest(
        attributes: ConversationActivity,
        initialState: ConversationActivity.ContentState
    ) throws -> Handle {
        let started = try Activity.request(
            attributes: attributes,
            content: ActivityContent(state: initialState, staleDate: nil),
            pushType: nil
        )
        return Handle(
            id: started.id,
            initialState: started.content.state,
            update: { content, alert in
                if let alert {
                    await started.update(content, alertConfiguration: alert)
                } else {
                    await started.update(content)
                }
            },
            end: { content, policy in
                await started.end(content, dismissalPolicy: policy)
            },
            observeDismissal: { onDismissed in
                Task { @MainActor in
                    for await state in started.activityStateUpdates {
                        guard !Task.isCancelled else { return }
                        if state == .ended || state == .dismissed {
                            onDismissed()
                            return
                        }
                    }
                }
            }
        )
    }
}
