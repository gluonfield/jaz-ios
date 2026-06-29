import Foundation
import Observation

struct PendingThreadMessage: Hashable, Sendable {
    var text: String
    var planRequested: Bool
    var attachments: [AttachmentUpload]
}

struct PendingMessageFocus: Hashable, Sendable {
    var seq: Int
    var token = UUID()
}

@MainActor
@Observable
final class NavigationStore {
    enum Route: Hashable {
        case feed
        case allThreads
        case newChat(projectPath: String?)
        case session(String)
    }

    var route: Route?
    var quickSwitcherPresented = false

    /// The session currently shown in the detail pane, if any. Canonical home
    /// for the route-unwrap that the thread lists used to each re-implement.
    var selectedSessionID: String? {
        if case let .session(selected) = route { return selected }
        return nil
    }

    var messageFocusRequests: [String: PendingMessageFocus] = [:]
    private var pendingVoiceSessions: Set<String> = []
    private var pendingMessages: [String: PendingThreadMessage] = [:]

    func selectSession(_ id: String, voice: Bool = false, messageSeq: Int? = nil) {
        if voice {
            pendingVoiceSessions.insert(id)
        }
        if let messageSeq {
            messageFocusRequests[id] = PendingMessageFocus(seq: messageSeq)
        }
        route = .session(id)
    }

    func selectSession(_ id: String, pendingMessage: PendingThreadMessage) {
        pendingMessages[id] = pendingMessage
        route = .session(id)
    }

    func showNewChat(projectPath: String? = nil) {
        route = .newChat(projectPath: projectPath)
    }

    func showFeed() {
        route = .feed
    }

    func showAllThreads() {
        route = .allThreads
    }

    func showQuickSwitcher() {
        quickSwitcherPresented = true
    }

    func takePendingVoice(for sessionID: String) -> Bool {
        pendingVoiceSessions.remove(sessionID) != nil
    }

    func takePendingMessage(for sessionID: String) -> PendingThreadMessage? {
        pendingMessages.removeValue(forKey: sessionID)
    }

    func takePendingMessageFocus(for sessionID: String) -> PendingMessageFocus? {
        messageFocusRequests.removeValue(forKey: sessionID)
    }

    func clear() {
        route = nil
        quickSwitcherPresented = false
        messageFocusRequests = [:]
        pendingVoiceSessions = []
        pendingMessages = [:]
    }
}
