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
    private let activities = ConversationActivities()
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
        !connection.isCloud && pushSupported
    }

    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: "jaz.notificationsEnabled") }
    }
    var progressEnabled: Bool {
        didSet { defaults.set(progressEnabled, forKey: "jaz.progressEnabled") }
    }

    static var environment: String {
        Bundle.main.object(forInfoDictionaryKey: "JazAPNSEnvironment") as? String ?? "development"
    }

    init(connection: ConnectionStore, navigation: NavigationStore, sessions: SessionStore, bots: BotStore, preferences: AppPreferences, defaults: UserDefaults = .standard) {
        self.connection = connection
        self.navigation = navigation
        self.sessions = sessions
        self.bots = bots
        self.preferences = preferences
        self.defaults = defaults
        replyOutbox = NotificationReplyOutbox(defaults: defaults)
        notificationsEnabled = defaults.object(forKey: "jaz.notificationsEnabled") as? Bool ?? true
        progressEnabled = defaults.object(forKey: "jaz.progressEnabled") as? Bool ?? true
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
        guard !connection.isCloud else { return nil }
        return (connection.repository as? RemoteSessionRepository)?.client
    }

    func activate() async {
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
                await register(token: token, client: client, operation: operation)
            }
        } else {
            try? await client.send("/v1/mobile/push", method: "DELETE", body: Optional<String>.none)
        }
        guard operation == generation, self.pushClient?.baseURL == client.baseURL else {
            return
        }
        if pushSupported {
            do {
                struct Status: Decodable {
                    var configured: Bool
                }
                let status: Status = try await client.get("/v1/mobile/push")
                guard operation == generation else {
                    return
                }
                pushSupported = true
                serverConfigured = status.configured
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

    func syncProgress() {
        let baseURL = connection.baseURL
        guard !baseURL.isEmpty, connection.repository != nil else {
            return
        }
        let installation = installationID(forBaseURL: baseURL)
        let catalog = bots.bots.filter { !$0.isGroup }.map {
            ConversationEntity(conversationID: $0.id, title: $0.name, kind: "bot", installationID: installation)
        } + chatSessions.filter { $0.archived != true }.map {
            ConversationEntity(conversationID: $0.id, title: $0.title ?? $0.slug, kind: "chat", installationID: installation)
        }
        SystemActionStore.conversations = catalog
        JazShortcuts.updateAppShortcutParameters()
        activities.reconcile(progress, client: pushClient, installationID: installation, enabled: progressEnabled)
    }

    var progress: [ConversationProgress] {
        bots.bots.map {
            ConversationProgress(
                id: $0.id, title: $0.name, kind: "bot",
                status: $0.waiting == true ? "waiting" : $0.isWorking ? "working" : $0.status == "error" ? "error" : "finished",
                completedAt: $0.completedAt
            )
        } + chatSessions.map {
            ConversationProgress(
                id: $0.id, title: $0.title ?? $0.slug, kind: "chat",
                status: $0.status == "running" ? "working" : $0.status == "interrupted" ? "waiting" : $0.status == "error" ? "error" : "finished",
                completedAt: $0.completedAt
            )
        }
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
        guard connection.repository != nil, let url = SystemActionStore.takeRequest() else {
            return
        }
        await open(url)
    }

    func sendToPrimaryBot(_ message: String) async throws -> Bot {
        let text = message.trimmed
        guard !text.isEmpty else { throw ShortcutSendError.emptyMessage }
        let operation = generation
        if connection.repository == nil {
            await connection.finishSavedConnectionVerification()
        }
        guard operation == generation, let repository = connection.repository else {
            throw APIError.missingRepository
        }
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }

        let bot = try await primaryBot(in: repository)
        try Task.checkCancellation()
        guard operation == generation, connection.repository === repository else {
            throw ShortcutSendError.connectionChanged
        }
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        guard let bot else { throw ShortcutSendError.noPrimaryBot }
        try await repository.sendBackgroundMessage(sessionID: bot.id, text: text)
        return bot
    }

    private func primaryBot(in repository: any SessionRepository) async throws -> Bot? {
        try await repository.listBots().first { $0.isMain && !$0.isGroup }
    }

    func open(_ url: URL) async {
        let operation = UUID()
        actionID = operation
        if connection.repository == nil {
            await connection.finishSavedConnectionVerification()
        }
        let baseURL = connection.baseURL
        guard actionID == operation, !baseURL.isEmpty, let repository = connection.repository else {
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let installation = query.first(where: { $0.name == "installation" })?.value,
           installation != installationID(forBaseURL: baseURL) {
            error = "This conversation belongs to a different server."
            return
        }
        if url.scheme?.lowercased() == "jaz", url.host?.lowercased() == "assistant" {
            let bot = try? await primaryBot(in: repository)
            guard actionID == operation, connection.repository === repository else {
                return
            }
            guard let bot else {
                navigation.showHome(.bots)
                return
            }
            let wantsVoice = query.contains { ($0.name == "voice" && $0.value == "1") || ($0.name == "mode" && $0.value == "voice") }
            let configured = wantsVoice ? await voiceConfigured() : false
            guard actionID == operation, connection.repository === repository else {
                return
            }
            let voice = wantsVoice && configured
            navigation.showBot(bot.id, voice: voice)
            return
        }
        guard let link = JazDeepLink.parse(url) else {
            return
        }
        switch link {
        case let .bot(id, voice):
            let configured = voice ? await voiceConfigured() : false
            guard actionID == operation, connection.baseURL == baseURL else {
                return
            }
            navigation.showBot(id, voice: voice && configured)
        case let .session(id, messageSeq, voice):
            let configured = voice ? await voiceConfigured() : false
            guard actionID == operation, connection.baseURL == baseURL else {
                return
            }
            navigation.selectSession(id, voice: voice && configured, messageSeq: messageSeq)
        default:
            navigation.open(link)
        }
    }

    func reset() {
        generation = UUID()
        actionID = UUID()
        let previousClient = pushClient
        let previous = activationTask
        let ending = activities.reset()
        activationTask = Task {
            await previous?.value
            try? await previousClient?.send("/v1/mobile/push", method: "DELETE", body: Optional<String>.none)
            await ending.value
        }
        SystemActionStore.conversations = []
        _ = SystemActionStore.takeRequest()
        SystemAppDelegate.pendingNotifications = []
        SystemVisibility.conversationID = nil
        serverConfigured = false
        pushSupported = !connection.isCloud
        error = ""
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

    private func register(token: String, client: APIClient, operation: UUID) async {
        struct Registration: Encodable {
            var token: String
            var environment: String
            var installation_id: String
        }
        do {
            try await client.send("/v1/mobile/push", method: "PUT", body: Registration(
                token: token, environment: Self.environment, installation_id: installationID(forBaseURL: client.baseURL)
            ))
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

    private func voiceConfigured() async -> Bool {
        guard let client = pushClient else {
            return false
        }
        guard let settings: LiveVoiceSettings = try? await client.get("/v1/settings/voice") else {
            return false
        }
        return settings.providers.contains { $0.id == settings.provider && $0.available }
    }

    private static func isUnsupportedPushError(_ error: APIError) -> Bool {
        if case let .http(status, _) = error {
            return status == 404 || status == 501
        }
        return false
    }

    func receive(_ notification: ConversationNotification) async {
        guard let client = pushClient else {
            guard !connection.isCloud else { return }
            SystemAppDelegate.pendingNotifications.append(notification)
            return
        }
        guard notification.installationID == installationID(forBaseURL: client.baseURL) else {
            error = "This notification belongs to a different server."
            return
        }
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

private enum ShortcutSendError: LocalizedError {
    case emptyMessage
    case noPrimaryBot
    case connectionChanged

    var errorDescription: String? {
        switch self {
        case .emptyMessage: "Enter or dictate a message to send."
        case .noPrimaryBot: "This Jaz workspace has no primary bot."
        case .connectionChanged: "The Jaz connection changed. Run the shortcut again."
        }
    }
}
