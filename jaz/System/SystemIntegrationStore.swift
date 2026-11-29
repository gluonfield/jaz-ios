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

    var isCloud: Bool {
        connection.isCloud
    }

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

    private var pushClient: APIClient? {
        if let local = connection.repository as? RemoteSessionRepository { return local.client }
        guard connection.capabilities?.push == true else { return nil }
        return (connection.repository as? CloudSessionRepository)?.client
    }

    func activate() async {
        await connection.resolveCloudCapabilities()
        let baseURL = connection.baseURL
        guard !baseURL.isEmpty, connection.repository != nil else {
            return
        }
        let operation = generation
        let previous = activationTask
        let client = pushClient
        let task = Task {
            await previous?.value
            guard operation == generation, connection.baseURL == baseURL else {
                return
            }
            guard let client, self.pushClient?.baseURL == client.baseURL else {
                error = ""
                serverConfigured = false
                pushSupported = false
                replyOutbox.recover(server: baseURL, preferences: preferences)
                return
            }
            pushSupported = true
            await activate(client: client, operation: operation)
        }
        activationTask = task
        await task.value
    }

    private func activate(client: APIClient, operation: UUID) async {
        let api = pushAPI(client)
        error = ""
        let center = UNUserNotificationCenter.current()
        notificationStatus = await center.notificationSettings().authorizationStatus
        if notificationsEnabled && notificationStatus == .notDetermined {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                notificationStatus = await center.notificationSettings().authorizationStatus
            } catch {
                self.error = error.localizedDescription
            }
        }
        guard operation == generation, self.pushClient?.baseURL == client.baseURL else {
            return
        }
        replyOutbox.recover(server: client.baseURL, preferences: preferences)
        if notificationsEnabled && (notificationStatus == .authorized || notificationStatus == .provisional) {
            UIApplication.shared.registerForRemoteNotifications()
            if let token = SystemAppDelegate.token {
                await register(token: token, api: api, operation: operation)
            }
        } else {
            try? await api.unregister()
        }
        guard operation == generation, self.pushClient?.baseURL == client.baseURL else {
            return
        }
        if pushSupported {
            do {
                let configured = try await api.configured()
                guard operation == generation else {
                    return
                }
                pushSupported = true
                serverConfigured = configured
            } catch let apiError as APIError where Self.isUnsupportedPushError(apiError) {
                guard operation == generation else {
                    return
                }
                pushSupported = false
                serverConfigured = false
                self.error = ""
            } catch {
                guard operation == generation else {
                    return
                }
                serverConfigured = false
                self.error = error.localizedDescription
            }
        }
        let pending = SystemAppDelegate.pendingNotifications
        SystemAppDelegate.pendingNotifications = []
        for notification in pending {
            await receive(notification)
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
        let previousAPI = pushClient.map(pushAPI)
        let previous = activationTask
        let cleanup = Task {
            await previous?.value
            try? await previousAPI?.unregister()
        }
        activationTask = cleanup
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

    private func pushAPI(_ client: APIClient) -> PushRegistrationAPI {
        PushRegistrationAPI(client: client, mode: connection.mode, installationID: installationID(forBaseURL: client.baseURL))
    }

    private func register(token: String, api: PushRegistrationAPI, operation: UUID) async {
        let client = api.client
        do {
            try await api.register(token: token, environment: Self.environment)
        } catch let apiError as APIError where Self.isUnsupportedPushError(apiError) {
            if operation == generation, self.pushClient?.baseURL == client.baseURL {
                pushSupported = false
                serverConfigured = false
                self.error = ""
            }
        } catch {
            if operation == generation, self.pushClient?.baseURL == client.baseURL {
                self.error = error.localizedDescription
            }
        }
    }

    private func voiceConfigured(_ repository: any SessionRepository) async -> Bool {
        guard let local = repository as? RemoteSessionRepository,
              let settings: LiveVoiceSettings = try? await local.client.get("/v1/settings/voice") else {
            return false
        }
        return settings.unavailableReason == nil
    }

    private static func isUnsupportedPushError(_ error: APIError) -> Bool {
        if case let .http(status, _) = error {
            return status == 404 || status == 501
        }
        return false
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
        if connection.isCloud {
            // Cloud notifications identify the thread, including bot side chats.
            if let bot = bots.bots.first(where: { $0.id == notification.sessionID }) {
                navigation.showBot(bot.id)
            } else {
                navigation.selectSession(notification.sessionID)
            }
            return
        }
        guard let client = pushClient else { return }
        if let reply = notification.reply, !reply.trimmed.isEmpty {
            let operation = generation
            let replyID = replyOutbox.begin(server: client.baseURL, sessionID: notification.sessionID, text: reply)
            do {
                struct Reply: Encodable {
                    var text: String
                    var request_id: String?
                }
                struct Message: Encodable {
                    var message: String
                }
                if notification.kind == "group" {
                    try await client.send("/v1/bots/\(notification.sessionID)/messages", method: "POST", body: GroupMessageRequest(text: reply, attachmentIDs: []))
                } else if let requestID = notification.requestID {
                    try await client.send("/v1/sessions/\(notification.sessionID)/interactive-response", method: "POST", body: Reply(text: reply, request_id: requestID))
                } else {
                    try await client.send("/v1/sessions/\(notification.sessionID)/agent/input", method: "POST", body: Message(message: reply))
                }
                replyOutbox.finish(replyID, sent: true)
            } catch {
                replyOutbox.finish(replyID, sent: false)
                if generation == operation && self.pushClient?.baseURL == client.baseURL {
                    replyOutbox.recover(server: client.baseURL, preferences: preferences)
                    self.error = "Your reply wasn’t sent. It’s saved in the conversation."
                }
                await notifyFailedReply(notification)
            }
        } else if notification.kind == "bot" || notification.kind == "group" {
            navigation.showBot(notification.sessionID)
        } else {
            navigation.selectSession(notification.sessionID)
        }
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
