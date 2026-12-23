import SwiftUI
import UniformTypeIdentifiers

/// A chat with a bot or group, written like a message: the + attaches files,
/// @ mentions bots, and the field names whom the message goes to.
struct ComposerMessaging: Equatable {
    var name: String
    var bots: [Bot]
}

/// What the composer's main button does for the current draft.
enum ComposerPrimaryAction: Equatable {
    case none
    case stop
    case voice
    case send

    static func resolve(running: Bool, hasContent: Bool, voiceAvailable: Bool) -> ComposerPrimaryAction {
        if hasContent {
            return .send
        }
        if running {
            return .stop
        }
        return voiceAvailable ? .voice : .none
    }
}

/// Key this view by `draftKey ?? sessionID` so transient state belongs to that draft.
struct ChatComposer: View, Equatable {
    @Environment(AppPreferences.self) private var preferences
    @Environment(WorkspaceFileStore.self) private var workspaceFiles
    @Environment(SkillCatalogStore.self) private var skillCatalog
    @Environment(AttachmentUploadStore.self) private var uploads
    @Environment(BotDictationStore.self) private var botDictation: BotDictationStore?
    @Environment(\.scenePhase) private var scenePhase
    var sessionID: String
    var fileSource: ComposerFileSource?
    /// An empty composer can stop a running turn.
    var running: Bool = false
    var stopping: Bool = false
    var planAvailable: Bool = true
    var draftKey: String? = nil
    var horizontalPadding: CGFloat = 12
    var topPadding: CGFloat = 4
    var messaging: ComposerMessaging? = nil
    /// Where a reply being written is kept, in a chat whose messages can be
    /// replied to. The chat's own, not a binding into it: SwiftUI counts a
    /// binding as changed on every redraw, so the composer would redraw for
    /// every streamed token.
    var replies: MessageInteractionState? = nil
    var onSend: (String, Bool, [AttachmentUpload], MessageReply?) -> Void
    var onQueue: ((String, Bool, [AttachmentUpload], MessageReply?) -> Void)? = nil
    var onVoice: (() -> Void)? = nil
    /// Stops the running turn.
    var onCancel: () -> Void = {}

    @State private var text = ""
    @State private var planRequested = false
    @State private var attachmentSource: AttachmentSource?
    @State private var dropTargeted = false
    @State private var importError: String?
    @State private var importingMedia = false
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var submissions = 0
    @State private var dictation = ComposerDictation()
    @FocusState private var focused: Bool

    /// Compared by its inputs, and its actions by whether they are offered.
    /// The chat redraws for every streamed token, and redrawing the composer
    /// rebuilds an open menu under the finger, which drops the press on Add to queue.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID &&
            lhs.fileSource == rhs.fileSource &&
            lhs.running == rhs.running &&
            lhs.stopping == rhs.stopping &&
            lhs.planAvailable == rhs.planAvailable &&
            lhs.draftKey == rhs.draftKey &&
            lhs.horizontalPadding == rhs.horizontalPadding &&
            lhs.topPadding == rhs.topPadding &&
            lhs.messaging == rhs.messaging &&
            lhs.replies === rhs.replies &&
            (lhs.onQueue == nil) == (rhs.onQueue == nil) &&
            (lhs.onVoice == nil) == (rhs.onVoice == nil)
    }

    var body: some View {
        VStack(spacing: 8) {
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            composerCard
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .jazAttachmentDropTarget(dropTargeted)
        .onDrop(
            of: AttachmentUploadLoader.droppedFileTypeIdentifiers,
            isTargeted: $dropTargeted,
            perform: handleDrop
        )
        .attachmentSources($attachmentSource, failure: $importError, importingMedia: $importingMedia, attach: attach)
        .composerDictationError(dictation)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                dictation.finish()
            }
        }
        .onDisappear {
            dictation.cancel()
            if externalDictationActive {
                botDictation?.stop()
            }
        }
        .onAppear {
            restoreDraft()
        }
        .onChange(of: externalDictationActive) { wasActive, isActive in
            if wasActive && !isActive {
                // A stopped background dictation writes its transcript into the bot's draft.
                restoreDraft()
            }
        }
        .onChange(of: replies?.draft?.id) { _, id in
            if id != nil { focused = true }
        }
        .onChange(of: planAvailable) { _, available in
            if !available {
                planRequested = false
            }
        }
    }

    private var composerCard: some View {
        ComposerBar(
            text: $text, focus: $focused, placeholder: placeholder,
            attachmentSource: $attachmentSource, importingMedia: importingMedia, mentionTokens: $mentionTokens,
            fileSource: fileSource, bots: messaging?.bots ?? [],
            optionsAvailable: offersPlan, planRequested: $planRequested,
            offersPlan: offersPlan, action: composerAction, recorder: recordingControls,
            micDisabled: listeningElsewhere, submissions: submissions, onRecord: startDictation
        ) {
            EmptyView()
        } accessories: {
            if let draft = replies?.draft {
                HStack(spacing: 4) {
                    MessageQuoteSnippet(reply: draft.reply)
                        // A new quote takes the old one's place inside the bar.
                        .id(draft.id)
                        .transition(.replyQuote)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(MessageMotion.replyBar) { replies?.draft = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(JazTheme.ink2)
                            .frame(width: 44, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel reply")
                }
                .padding(.leading, 6)
                .transition(.replyBar)
            }
            DraftAttachmentTiles(attachments: attachments, uploads: uploads, onRemove: removeAttachment)
        }
        .onChange(of: text) { _, value in
            pruneMentionTokens(for: value)
            persistDraft()
        }
    }
}

extension ChatComposer {
    private var placeholder: String {
        if let messaging { return "Message \(messaging.name)" }
        return "Reply to jaz"
    }

    /// Plan mode belongs to agent threads; a bot or group is messaged.
    private var offersPlan: Bool {
        planAvailable && messaging == nil
    }

    private var effectiveDraftKey: String {
        draftKey ?? sessionID
    }

    private var composerAction: ComposerAction {
        switch ComposerPrimaryAction.resolve(running: running, hasContent: hasContent, voiceAvailable: onVoice != nil) {
        case .none: return .none
        case .stop: return .stop(stopping: stopping, onCancel)
        case .voice: return onVoice.map { .voice(enabled: true, $0) } ?? .none
        case .send:
            let queue: (() -> Void)? = running ? onQueue.map { queue in { submit(via: queue) } } : nil
            return .send(enabled: !sendDisabled, failedUpload: failedUpload, queue: queue, submitComposer)
        }
    }

    /// Start Dictation is recording to this chat; the unified composer surface hosts its controls.
    private var externalDictationActive: Bool {
        botDictation?.records(inChat: sessionID) == true
    }

    private var recordingControls: ComposerDictationControls? {
        if externalDictationActive, let botDictation {
            return ComposerDictationControls(botDictation: botDictation) {
                botDictation.send { transcript in
                    onSend(transcript, false, [], replies?.draft?.reply)
                    withAnimation(MessageMotion.replyBar) { replies?.draft = nil }
                }
            }
        }
        return dictation.phase == nil ? nil : ComposerDictationControls(dictation: dictation)
    }

    /// One microphone: Start Dictation's recording keeps this composer's closed.
    private var listeningElsewhere: Bool {
        botDictation?.recording != nil
    }

    private func startDictation() {
        dictation.startWithDisposition { transcript, disposition in
            let updated = ComposerDictation.inserting(transcript, into: text)
            text = updated
            persistDraft(text: updated)
            if disposition == .send { submitComposer() }
        }
    }

    /// The draft's files. They live with their uploads, outside the view, so
    /// they are still here, and sent, when the thread is opened again.
    private var attachments: [AttachmentUpload] {
        uploads.draft(effectiveDraftKey)
    }

    private var hasContent: Bool {
        !text.trimmed.isEmpty || !attachments.isEmpty
    }

    private var failedUpload: Bool {
        uploads.hasFailure(in: effectiveDraftKey)
    }

    /// A draft sends while its files are still uploading, and the message
    /// waits for them. One that failed is retried or removed first.
    private var sendDisabled: Bool {
        !hasContent || failedUpload || importingMedia
    }

    private func pruneMentionTokens(for value: String) {
        mentionTokens = mentionTokens.filter { display, _ in
            value.contains(display)
        }
    }

    private var visibleMentionTokens: [InlineMentionToken] {
        mentionTokens.values.sorted { lhs, rhs in
            lhs.display.localizedStandardCompare(rhs.display) == .orderedAscending
        }
    }

    private func removeMention(_ token: InlineMentionToken) {
        text = MentionCodec.remove(token, from: text)
        mentionTokens[token.display] = nil
        persistDraft()
        focused = true
    }

    private func attach(_ upload: AttachmentUpload) {
        uploads.attach(upload, to: effectiveDraftKey, sessionID: sessionID)
    }

    private func removeAttachment(_ id: AttachmentUpload.ID) {
        uploads.remove(id, from: effectiveDraftKey)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { AttachmentUploadLoader.canLoadDroppedFile(from: $0) }
        guard !fileProviders.isEmpty else { return false }
        Task {
            do {
                try await AttachmentUploadLoader.loadDroppedFiles(from: fileProviders).forEach(attach)
            } catch {
                importError = error.localizedDescription
            }
        }
        return true
    }

    private func submitComposer() {
        submit(via: onSend)
    }

    private func submit(via send: (String, Bool, [AttachmentUpload], MessageReply?) -> Void) {
        guard !sendDisabled else { return }
        let outgoing = MentionCodec.expandMentions(
            in: text.trimmed,
            insertedTokens: mentionTokens,
            fileIndex: fileSource.flatMap { workspaceFiles.indexes[$0] },
            skills: skillCatalog.skills
        )
        let outgoingAttachments = uploads.take(effectiveDraftKey)
        guard !outgoing.isEmpty || !outgoingAttachments.isEmpty else { return }
        submissions += 1
        send(outgoing, offersPlan && planRequested, outgoingAttachments, replies?.draft?.reply)
        withAnimation(MessageMotion.replyBar) { replies?.draft = nil }
        // Sending hands the screen back to the transcript.
        focused = false
        text = ""
        mentionTokens = [:]
        planRequested = false
        preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: effectiveDraftKey)
    }

    private func restoreDraft() {
        let draft = preferences.composerDraft(for: effectiveDraftKey)
        mentionTokens = draft.tokens
        text = draft.text
    }

    private func persistDraft(text value: String? = nil) {
        preferences.setDraft(
            ComposerDraft(text: value ?? text, tokens: mentionTokens),
            for: effectiveDraftKey
        )
    }
}
