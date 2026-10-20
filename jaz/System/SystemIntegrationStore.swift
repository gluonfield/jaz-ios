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
    private(set) var error = ""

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

    private var client: APIClient? {
        (connection.repository as? RemoteSessionRepository)?.client
    }

    func activate() async {
        guard let client else {
            return
        }
        let operation = generation
        let previous = activationTask
        let task = Task {
            await previous?.value
            guard operation == generation, self.client?.baseURL == client.baseURL else {
                return
            }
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
        guard operation == generation, self.client?.baseURL == client.baseURL else {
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
        guard operation == generation, self.client?.baseURL == client.baseURL else {
            return
        }
        do {
            struct Status: Decodable {
                var configured: Bool
            }
            let status: Status = try await client.get("/v1/mobile/push")
            guard operation == generation else {
                return
            }
            serverConfigured = status.configured
        } catch {
            guard operation == generation else {
                return
            }
            serverConfigured = false
            self.error = error.localizedDescription
        }
        let pending = SystemAppDelegate.pendingNotifications
        SystemAppDelegate.pendingNotifications = []
        for notification in pending {
            await receive(notification)
        }
        await openPendingAction()
    }

    func syncProgress() {
        guard let client else {
            return
        }
        let installation = installationID(for: client)
        let catalog = bots.bots.filter { !$0.isGroup }.map {
            ConversationEntity(conversationID: $0.id, title: $0.name, kind: "bot", installationID: installation)
        } + chatSessions.filter { $0.archived != true }.map {
            ConversationEntity(conversationID: $0.id, title: $0.title ?? $0.slug, kind: "chat", installationID: installation)
        }
        SystemActionStore.conversations = catalog
        JazShortcuts.updateAppShortcutParameters()
        activities.reconcile(progress, client: client, installationID: installation, environment: Self.environment, enabled: progressEnabled)
    }

    var progress: [ConversationProgress] {
        bots.bots.map {
            ConversationProgress(
                id: $0.id, title: $0.name, kind: "bot",
                status: $0.waiting == true ? "waiting" : $0.isWorking ? "working" : $0.status == "error" ? "error" : "finished",
                detail: $0.waiting == true ? "Needs your answer" : $0.isWorking ? "Working" : $0.status == "error" ? "Work stopped" : "Finished"
            )
        } + chatSessions.map {
            ConversationProgress(
                id: $0.id, title: $0.title ?? $0.slug, kind: "chat",
                status: $0.status == "running" ? "working" : $0.status == "interrupted" ? "waiting" : $0.status == "error" ? "error" : "finished",
                detail: $0.status == "running" ? "Working" : $0.status == "interrupted" ? "Work paused" : $0.status == "error" ? "Work stopped" : "Finished"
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
        guard client != nil, let url = SystemActionStore.takeRequest() else {
            return
        }
        await open(url)
    }

    func open(_ url: URL) async {
        guard let client else {
            return
        }
        let operation = UUID()
        actionID = operation
        if let installation = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "installation" })?.value,
           installation != installationID(for: client) {
            error = "This conversation belongs to a different server."
            return
        }
        if url.scheme?.lowercased() == "jaz", url.host?.lowercased() == "assistant" {
            let response: BotsResponse? = try? await client.get("/v1/bots")
            guard actionID == operation, self.client?.baseURL == client.baseURL else {
                return
            }
            guard let bot = response?.bots?.first(where: \.isMain) else {
                navigation.showHome(.bots)
                return
            }
            let wantsVoice = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "voice" && $0.value == "1" } == true
            let configured = wantsVoice ? await voiceConfigured(client) : false
            guard actionID == operation, self.client?.baseURL == client.baseURL else {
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
            let configured = voice ? await voiceConfigured(client) : false
            guard actionID == operation, self.client?.baseURL == client.baseURL else {
                return
            }
            navigation.showBot(id, voice: voice && configured)
        case let .session(id, messageSeq, voice):
            let configured = voice ? await voiceConfigured(client) : false
            guard actionID == operation, self.client?.baseURL == client.baseURL else {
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
        let previousClient = client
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
        error = ""
    }

    func registrationFailed(_ message: String) {
        error = message
    }

    private func installationID(for client: APIClient) -> String {
        let key = "jaz.pushInstallation.\(client.baseURL)"
        if let id = defaults.string(forKey: key) {
            return id
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }

    var currentInstallationID: String {
        client.map { installationID(for: $0) } ?? ""
    }

    private func register(token: String, client: APIClient, operation: UUID) async {
        struct Registration: Encodable {
            var token: String
            var environment: String
            var installation_id: String
        }
        do {
            try await client.send("/v1/mobile/push", method: "PUT", body: Registration(
                token: token, environment: Self.environment, installation_id: installationID(for: client)
            ))
        } catch {
            if operation == generation, self.client?.baseURL == client.baseURL {
                self.error = error.localizedDescription
            }
        }
    }

    private func voiceConfigured(_ client: APIClient) async -> Bool {
        guard let settings: LiveVoiceSettings = try? await client.get("/v1/settings/voice") else {
            return false
        }
        return settings.providers.contains { $0.id == settings.provider && $0.available }
    }

    func receive(_ notification: ConversationNotification) async {
        guard let client else {
            SystemAppDelegate.pendingNotifications.append(notification)
            return
        }
        guard notification.installationID == installationID(for: client) else {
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
                if generation == operation && self.client?.baseURL == client.baseURL {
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
