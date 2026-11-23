import Foundation

/// A frozen first message and its session options. A retry belongs to exactly
/// this submission, even while the composer remains editable.
struct NewChatSubmission: Equatable {
    enum Intent: Equatable {
        case message(String)
        case voice
    }

    var agent: String
    var project: Project?
    var spaceID: String? = nil
    var worktree: Bool
    var model: String
    var reasoningEffort: String
    var prompt: String
    var mentionTokens: [String: InlineMentionToken]
    var attachments: [AttachmentUpload]
    var planRequested: Bool
    var intent: Intent

    var voice: Bool { intent == .voice }

    var initialMessage: String? {
        guard case let .message(text) = intent else { return nil }
        return text
    }
}

@MainActor
final class NewChatLaunch {
    let submission: NewChatSubmission
    /// When the message was sent; the thread shows it from this moment.
    let startedAt: Date
    private let route: NavigationStore.Route?
    private(set) var sessionID: String?
    private var active = true

    init(submission: NewChatSubmission, route: NavigationStore.Route?, startedAt: Date = .now) {
        self.submission = submission
        self.route = route
        self.startedAt = startedAt
    }

    func owns(route: NavigationStore.Route?) -> Bool {
        active && self.route == route
    }

    func abandon() {
        active = false
    }

    func perform(store: SessionStore) async -> String? {
        guard active else { return nil }
        do {
            if sessionID == nil {
                let session = try await store.createSession(
                    agent: submission.agent,
                    project: submission.project,
                    title: submission.initialMessage,
                    worktree: submission.worktree,
                    model: submission.model,
                    reasoningEffort: submission.reasoningEffort,
                    spaceID: submission.spaceID
                )
                sessionID = session.id
            }
            guard active, let sessionID, case let .message(message) = submission.intent else { return nil }
            return await store.startThread(
                sessionID: sessionID,
                text: message,
                planRequested: submission.planRequested,
                attachments: submission.attachments,
                at: startedAt
            )
        } catch {
            return error.localizedDescription
        }
    }
}
