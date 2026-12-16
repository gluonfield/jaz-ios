import AppIntents
import Observation
import UIKit
import UserNotifications

@MainActor
@Observable
final class SystemIntegrationStore {
    private let connection: ConnectionStore
    private let navigation: NavigationStore
    private let sessions: SessionStore
    private let bots: BotStore
    private let preferences: AppPreferences
    private let defaults: UserDefaults
    private let replyOutbox: NotificationReplyOutbox
    private let appIsActive: @MainActor () -> Bool
    private var generation = UUID()
    private var activationTask: Task<Void, Never>?
    private var actionID = UUID()

    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var serverConfigured = false
    private(set) var pushSupported = true
    private(set) var error = ""
    var widgetReview: URL?

    var supportsPush: Bool {
        pushSupported && (!connection.isCloud || connection.capabilities?.push == true)
    }

    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: "jaz.notificationsEnabled") }
    }

    static var environment: String {
        Bundle.main.object(forInfoDictionaryKey: "JazAPNSEnvironment") as? String ?? "development"
    }

    init(
        connection: ConnectionStore,
        navigation: NavigationStore,
        sessions: SessionStore,
        bots: BotStore,
        preferences: AppPreferences,
        defaults: UserDefaults = .standard,
        appIsActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.connection = connection
        self.navigation = navigation
        self.sessions = sessions
        self.bots = bots
        self.preferences = preferences
        self.defaults = defaults
        self.appIsActive = appIsActive
        replyOutbox = NotificationReplyOutbox(defaults: defaults)
        notificationsEnabled = defaults.object(forKey: "jaz.notificationsEnabled") as? Bool ?? true
        SystemAppDelegate.receiveToken = { [weak self] _ in
            Task {
                await self?.activate()
            }
        }
        SystemAppDelegate.receiveNotification = { [weak self] notification in
            await self?.receive(notification)
        }
    }

    private func pushRegistration(for repository: any SessionRepository) -> PushRegistrationAPI? {
        if let cloud = repository as? CloudSessionRepository, connection.capabilities?.push == true {
            return .init(client: cloud.client, mode: .cloud, installationID: installationID(forBaseURL: repository.baseURL))
        }
        if let local = repository as? RemoteSessionRepository {
            return .init(client: local.client, mode: .local, installationID: installationID(forBaseURL: repository.baseURL))
        }
        return nil
    }

    func activate() async {
        await connection.resolveCapabilities()
        guard let repository = connection.repository else { return }
        let operation = generation
        let previous = activationTask
        let registration = pushRegistration(for: repository)
        let task = Task {
            await previous?.value
            let isCurrent = { self.generation == operation && self.connection.repository === repository }
            guard isCurrent() else { return }
            error = ""
            pushSupported = registration != nil
            replyOutbox.recover(server: repository.baseURL, preferences: preferences)
            if let registration {
                await configurePush(registration, isCurrent: isCurrent)
            } else {
                serverConfigured = false
            }
            guard isCurrent() else { return }
            let pending = SystemAppDelegate.pendingNotifications
            SystemAppDelegate.pendingNotifications = []
            for notification in pending {
                await receive(notification)
            }
        }
        activationTask = task
        await task.value
    }

    private func configurePush(_ registration: PushRegistrationAPI, isCurrent: () -> Bool) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard isCurrent() else { return }
        notificationStatus = status
        // The notification delegate can silence only foreground deliveries.
        let canUseRemotePush = SystemNotificationDelivery.current == .standard
        if canUseRemotePush && notificationsEnabled && notificationStatus == .notDetermined {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                let updated = await center.notificationSettings().authorizationStatus
                guard isCurrent() else { return }
                notificationStatus = updated
            } catch {
                guard isCurrent() else { return }
                self.error = error.localizedDescription
            }
        }
        let isAuthorized = notificationStatus == .authorized || notificationStatus == .provisional
        do {
            if !notificationsEnabled || (canUseRemotePush && !isAuthorized) {
                try await registration.unregister()
            } else if canUseRemotePush {
                UIApplication.shared.registerForRemoteNotifications()
                if let token = SystemAppDelegate.token {
                    try await registration.register(token: token, environment: Self.environment)
                }
            }
        } catch {
            guard isCurrent() else { return }
            recordPushError(error)
        }
        guard isCurrent(), pushSupported else { return }
        do {
            let configured = try await registration.configured()
            guard isCurrent() else { return }
            serverConfigured = configured
        } catch {
            guard isCurrent() else { return }
            recordPushError(error)
        }
    }

    private func recordPushError(_ failure: Error) {
        serverConfigured = false
        if let apiError = failure as? APIError, case let .http(status, _) = apiError, status == 404 || status == 501 {
            pushSupported = false
            error = ""
        } else {
            error = failure.localizedDescription
        }
    }

    /// The bots and chats Shortcuts can open; nil while no server is connected.
    var conversations: [ConversationEntity]? {
        let baseURL = connection.baseURL
        guard !baseURL.isEmpty, connection.repository != nil else {
            return nil
        }
        let installation = installationID(forBaseURL: baseURL)
        return bots.bots.filter { !$0.isGroup }.map {
            ConversationEntity(conversationID: $0.id, title: $0.name, kind: "bot", installationID: installation)
        } + chatSessions.filter { $0.archived != true }.map {
            ConversationEntity(conversationID: $0.id, title: $0.title ?? $0.slug, kind: "chat", installationID: installation)
        }
    }

    /// Saves them for Shortcuts; a disconnected app keeps the last list.
    func syncConversations() {
        guard let conversations else {
            return
        }
        SystemActionStore.conversations = conversations
        JazShortcuts.updateAppShortcutParameters()
    }

    private var chatSessions: [JazSession] {
        var chats = sessions.sessions.filter { ($0.sourceType ?? "").isEmpty }
        if let selected = navigation.selectedSessionID,
           !chats.contains(where: { $0.id == selected }),
           let session = sessions.details[selected]?.session,
           !bots.bots.contains(where: { $0.id == selected }) {
            chats.append(session)
        }
        return chats
    }

    func openPendingAction() async {
        guard appIsActive(), let url = SystemActionStore.takeRequest(matching: { url in
            // The primary voice screen can present while Jaz restores the connection.
            connection.repository != nil || Self.isPrimaryVoice(URLComponents(url: url, resolvingAgainstBaseURL: false))
        }) else { return }
        await open(url)
    }

    private static func isPrimaryVoice(_ components: URLComponents?) -> Bool {
        components?.scheme?.lowercased() == "jaz" && components?.host?.lowercased() == "assistant"
            && components?.queryItems?.contains { ($0.name == "voice" && $0.value == "1") || ($0.name == "mode" && $0.value == "voice") } == true
    }

    private func openPrimaryVoice(installation: String?) {
        if let installation,
           connection.baseURL.isEmpty || installation != currentInstallationID {
            error = "This conversation belongs to a different server."
            return
        }
        // Leave the current voice or dictation owning the microphone.
        guard !IdleTimerGuard.shared.isIdleTimerDisabled else { return }
        navigation.openPrimaryVoice(botID: connection.cachedPrimaryVoiceBot?.id)
    }

    func open(_ url: URL) async {
        let operation = UUID()
        actionID = operation
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let installation = components?.queryItems?.first(where: { $0.name == "installation" })?.value
        if Self.isPrimaryVoice(components) {
            openPrimaryVoice(installation: installation)
            return
        }
        guard let repository = await connection.restoredRepository(), actionID == operation else {
            return
        }
        if let installation, installation != installationID(forBaseURL: repository.baseURL) {
            error = "This conversation belongs to a different server."
            return
        }
        let link: JazDeepLink
        if components?.scheme?.lowercased() == "jaz", components?.host?.lowercased() == "assistant" {
            let bot = try? await repository.primaryBot()
            link = bot.map { .bot(id: $0.id) } ?? .bots
        } else if let parsed = JazDeepLink.parse(url) {
            link = parsed
        } else {
            return
        }
        guard actionID == operation, connection.repository === repository else { return }
        let destination = await availableDestination(for: link, repository: repository)
        guard !Task.isCancelled, actionID == operation, connection.repository === repository else { return }
        widgetReview = nil
        if case .publishedApp = destination, components?.queryItems?.contains(where: { $0.name == "widgetReview" }) == true {
            widgetReview = ArtifactCatalog.sources.first { $0.reviewLink == url && $0.expires > Date() }?.reviewLink
        }
        navigation.open(destination)
    }

    private func availableDestination(for link: JazDeepLink, repository: any SessionRepository) async -> JazDeepLink {
        switch link {
        case let .bot(id, true):
            .bot(id: id, voice: await voiceConfigured(repository))
        case let .session(id, messageSeq, true):
            .session(id: id, messageSeq: messageSeq, voice: await voiceConfigured(repository))
        default:
            link
        }
    }

    @discardableResult
    func reset() -> Task<Void, Never> {
        generation = UUID()
        actionID = UUID()
        let previousAPI = connection.repository.flatMap(pushRegistration(for:))
        let previous = activationTask
        let cleanup = Task {
            await previous?.value
            try? await previousAPI?.unregister()
        }
        activationTask = cleanup
        widgetReview = nil
        ArtifactCatalog.clear()
        SystemActionStore.conversations = []
        _ = SystemActionStore.takeRequest()
        SystemAppDelegate.pendingNotifications = []
        SystemVisibility.conversationID = nil
        serverConfigured = false
        pushSupported = true
        error = ""
        return cleanup
    }

    func registrationFailed(_ message: String) {
        guard supportsPush else { return }
        error = message
    }

    private func installationID(forBaseURL baseURL: String) -> String {
        let key = "jaz.pushInstallation.\(baseURL)"
        if let id = defaults.string(forKey: key) {
            return id
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }

    var currentInstallationID: String {
        let baseURL = connection.baseURL
        return baseURL.isEmpty ? "" : installationID(forBaseURL: baseURL)
    }

    private func voiceConfigured(_ repository: any SessionRepository) async -> Bool {
        guard case let .success(backend) = await connection.resolveLiveVoiceBackend(for: repository),
              let settings = try? await backend.fetchSettings() else {
            return false
        }
        connection.rememberVoiceSettings(settings, from: repository)
        return settings.unavailableReason == nil
    }

    func receive(_ notification: ConversationNotification) async {
        guard let repository = connection.repository else {
            SystemAppDelegate.pendingNotifications.append(notification)
            return
        }
        guard notification.installationID == installationID(forBaseURL: repository.baseURL) else {
            error = "This notification belongs to a different server."
            return
        }
        if let reply = notification.reply, !reply.trimmed.isEmpty {
            let operation = generation
            let server = repository.baseURL
            let replyID = replyOutbox.begin(server: server, sessionID: notification.sessionID, text: reply)
            do {
                try await deliverNotificationReply(reply, for: notification, via: repository)
                replyOutbox.finish(replyID, sent: true)
            } catch {
                replyOutbox.finish(replyID, sent: false)
                if generation == operation && connection.repository === repository {
                    replyOutbox.recover(server: server, preferences: preferences)
                    self.error = "Your reply wasn’t sent. It’s saved in the conversation."
                }
                await notifyFailedReply(notification)
            }
            return
        }

        if notification.kind == "bot" || notification.kind == "group" {
            navigation.showBot(notification.sessionID)
        } else if connection.isCloud, let bot = bots.bots.first(where: { $0.id == notification.sessionID }) {
            navigation.showBot(bot.id)
        } else {
            navigation.selectSession(notification.sessionID)
        }
    }

    private func deliverNotificationReply(
        _ reply: String,
        for notification: ConversationNotification,
        via repository: any SessionRepository
    ) async throws {
        if notification.kind == "group" {
            try await repository.postGroupMessage(
                groupID: notification.sessionID,
                request: GroupMessageRequest(text: reply, attachmentIDs: [])
            )
            return
        }
        if let requestID = notification.requestID, !connection.isCloud {
            try await repository.answerInteractive(
                sessionID: notification.sessionID,
                request: InteractiveResponseRequest(requestID: requestID, text: reply)
            )
            return
        }
        try await repository.sendBackgroundMessage(sessionID: notification.sessionID, text: reply)
    }

    private func notifyFailedReply(_ notification: ConversationNotification) async {
        let content = UNMutableNotificationContent()
        content.title = "Reply wasn’t sent"
        content.body = "Tap to open the conversation and retry."
        content.categoryIdentifier = "JAZ_OPEN"
        content.userInfo = [
            "session_id": notification.sessionID,
            "kind": notification.kind,
            "installation_id": notification.installationID
        ]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
