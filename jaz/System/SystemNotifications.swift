import UIKit
import UserNotifications

enum SystemNotificationDelivery {
    case standard
    case xctest

    static let current = detect(in: ProcessInfo.processInfo.environment)

    static func detect(in environment: [String: String]) -> Self {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["XCTestBundlePath"] != nil {
            return .xctest
        }
        return .standard
    }

    var foregroundPresentationOptions: UNNotificationPresentationOptions {
        self == .standard ? [.banner, .list, .sound] : [.banner, .list]
    }
}

nonisolated struct ConversationNotification: Sendable {
    var sessionID: String
    var kind: String
    var installationID: String
    var requestID: String?
    var reply: String?

    init?(userInfo: [AnyHashable: Any], reply: String? = nil) {
        guard let sessionID = userInfo["session_id"] as? String,
              !sessionID.isEmpty,
              let installationID = userInfo["installation_id"] as? String
        else {
            return nil
        }
        self.sessionID = sessionID
        kind = userInfo["kind"] as? String ?? "chat"
        self.installationID = installationID
        requestID = userInfo["request_id"] as? String
        self.reply = reply
    }
}

@MainActor
final class SystemAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var token: String?
    static var receiveToken: ((String) -> Void)?
    static var receiveNotification: ((ConversationNotification) async -> Void)?
    static var pendingNotifications: [ConversationNotification] = []

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reply = UNTextInputNotificationAction(
            identifier: "JAZ_REPLY",
            title: "Reply",
            options: [.authenticationRequired],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Message"
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "JAZ_REPLY", actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: "JAZ_OPEN", actions: [], intentIdentifiers: [])
        ])
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let changed = Self.token != token
        Self.token = token
        if changed {
            Self.receiveToken?(token)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .jazPushRegistrationFailed, object: error.localizedDescription)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let reply = (response as? UNTextInputNotificationResponse)?.userText
        guard let notification = ConversationNotification(userInfo: response.notification.request.content.userInfo, reply: reply) else {
            return
        }
        if let receive = Self.receiveNotification {
            await receive(notification)
        } else {
            Self.pendingNotifications.append(notification)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let sessionID = info["session_id"] as? String
        if sessionID == SystemVisibility.conversationID {
            return []
        }
        return SystemNotificationDelivery.current.foregroundPresentationOptions
    }
}

@MainActor
enum SystemVisibility {
    static var conversationID: String?
}

extension Notification.Name {
    static let jazPushRegistrationFailed = Notification.Name("jaz.pushRegistrationFailed")
}
