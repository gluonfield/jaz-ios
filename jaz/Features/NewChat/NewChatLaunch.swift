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
    var environmentID: String? = nil
    var gitRepos: [ThreadGitRepoInput]? = nil
    var executorTarget: String? = nil
    var deviceGrantID: String? = nil
    var personalSourcesEnabled: Bool? = nil
    var worktree: Bool?
    var model: String
    var reasoningEffort: String
    var prompt: String
    var mentionTokens: [String: InlineMentionToken]
    var attachments: [AttachmentUpload]
    var planRequested: Bool
    var intent: Intent

    var voice: Bool { intent == .voice }

    var openingTurn: OpeningTurn? {
        guard let text = initialMessage, !text.trimmed.isEmpty || !attachments.isEmpty,
              attachments.count <= 5,
              attachments.reduce(0, { $0 + $1.data.count }) <= 8 * 1024 * 1024 else { return nil }

        let images = attachments.compactMap { attachment -> TurnImage? in
            guard let type = attachment.mimeType, UploadPicture.inlineMIMETypes.contains(type),
                  !attachment.data.isEmpty, attachment.data.count <= 3 * 1024 * 1024 else { return nil }
            return TurnImage(base64: attachment.data.base64EncodedString(), mediaType: type)
        }
        // Arbitrary files require a run ID for uploading.
        guard images.count == attachments.count else { return nil }
        return OpeningTurn(text: text, images: images.isEmpty ? nil : images, planRequested: planRequested ? true : nil)
    }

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
    private let onMessageAccepted: () -> Void
    private let submissionID = UUID()
    private var createSession: SessionCreation?
    private var createdSession: JazSession?
    private var uploaded: [Attachment]?
    private weak var repository: (any SessionRepository)?
    var sessionID: String? { createdSession?.id }

    private var active = true

    init(
        submission: NewChatSubmission,
        route: NavigationStore.Route?,
        startedAt: Date = .now,
        onMessageAccepted: @escaping () -> Void = {}
    ) {
        self.submission = submission
        self.route = route
        self.startedAt = startedAt
        self.onMessageAccepted = onMessageAccepted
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
            if createdSession == nil {
                let create: SessionCreation
                if let prepared = createSession {
                    create = prepared
                } else {
                    let canonical = await store.supportsOpeningTurn()
                    repository = store.connection.repository
                    guard active, !Task.isCancelled else { return nil }
                    create = try store.prepareSessionCreation(
                        agent: submission.agent,
                        project: submission.project,
                        title: store.connection.isCloud ? nil : submission.initialMessage,
                        worktree: submission.worktree,
                        model: submission.model,
                        reasoningEffort: submission.reasoningEffort,
                        spaceID: submission.spaceID,
                        environmentID: submission.environmentID,
                        gitRepos: submission.gitRepos,
                        executorTarget: submission.executorTarget,
                        deviceGrantID: submission.deviceGrantID,
                        personalSourcesEnabled: submission.personalSourcesEnabled,
                        openingTurn: canonical ? submission.openingTurn : nil,
                        creationID: canonical ? submissionID.uuidString : nil,
                        onOpeningTurnAccepted: onMessageAccepted
                    )
                    createSession = create
                }
                createdSession = try await create()
                createSession = nil
            }
            guard active, let createdSession, case let .message(message) = submission.intent else { return nil }
            if createdSession.openingTurnID != nil {
                // Created with its first message: the thread opens showing it.
                await store.adoptOpeningTurn(
                    sessionID: createdSession.id,
                    text: message,
                    attachments: submission.attachments,
                    at: startedAt,
                    sendID: submissionID
                )
                return nil
            }
            guard let repository, store.connection.repository === repository else { throw CancellationError() }
            if uploaded == nil {
                uploaded = try await store.uploads.uploaded(submission.attachments, sessionID: createdSession.id)
            }
            guard let uploaded, active else { return nil }
            let request = SubmitTurn(
                text: message.trimmed,
                attachments: uploaded,
                planRequested: submission.planRequested,
                clientRequestID: submissionID.uuidString
            )
            try await store.admitTurn(
                sessionID: createdSession.id, request: request, repository: repository, onAccepted: onMessageAccepted
            )
            await store.showFirstMessage(
                sessionID: createdSession.id,
                text: message,
                attachments: uploaded.map { LiveAttachment($0) },
                at: startedAt,
                sendID: submissionID
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
