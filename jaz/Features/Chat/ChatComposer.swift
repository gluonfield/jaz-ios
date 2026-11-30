// Chat composer: the message input, mention suggestion UI, draft/mention
// chips, and the flow layout they rely on. Extracted from the former
// TranscriptComponents grab-bag.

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
        return voiceAvailable ? .voice : .send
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
    var fileRoot: String?
    /// A turn is running: the draft queues behind it and the empty composer stops it.
    /// A bot's chat has none, since a message to a working bot steers it.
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
    /// Delivers into the running turn instead of queueing; nil when it can't be steered.
    var onSendNow: ((String, Bool, [AttachmentUpload], MessageReply?) -> Void)? = nil
    var textOnlySteer = false
    var onVoice: (() -> Void)? = nil
    /// Stops the running turn.
    var onCancel: () -> Void = {}

    @State private var text = ""
    @State private var planRequested = false
    @State private var attachmentSource: AttachmentSource?
    @State private var dropTargeted = false
    @State private var importError: String?
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var dismissedMentionStart: Int?
    @State private var submissions = 0
    @State private var dictation = ComposerDictation()
    @FocusState private var focused: Bool

    /// Compared by its inputs, and its actions by whether they are offered.
    /// The chat redraws for every streamed token, and redrawing the composer
    /// rebuilds an open menu under the finger, which drops the press on Send now.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID &&
            lhs.fileRoot == rhs.fileRoot &&
            lhs.running == rhs.running &&
            lhs.stopping == rhs.stopping &&
            lhs.planAvailable == rhs.planAvailable &&
            lhs.draftKey == rhs.draftKey &&
            lhs.horizontalPadding == rhs.horizontalPadding &&
            lhs.topPadding == rhs.topPadding &&
            lhs.messaging == rhs.messaging &&
            lhs.replies === rhs.replies &&
            (lhs.onSendNow == nil) == (rhs.onSendNow == nil) &&
            lhs.textOnlySteer == rhs.textOnlySteer &&
            (lhs.onVoice == nil) == (rhs.onVoice == nil)
    }

    var body: some View {
        VStack(spacing: 8) {
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            mentionSuggestions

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
        .attachmentSources($attachmentSource, failure: $importError, attach: attach)
        .alert("Could not dictate", isPresented: Binding(
            get: { dictation.error != nil },
            set: { if !$0 { dictation.error = nil } }
        )) {
            Button("OK", role: .cancel) { dictation.error = nil }
        } message: {
            Text(dictation.error ?? "")
        }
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
        .task(id: normalizedFileRoot) {
            guard let normalizedFileRoot else { return }
            await workspaceFiles.load(root: normalizedFileRoot)
        }
        .task {
            await skillCatalog.load()
        }
    }

    @ViewBuilder
    private var mentionSuggestions: some View {
        if let trigger = activeMentionTrigger {
            let panel = mentionPanel(for: trigger)
            MentionSuggestionPanel(
                title: panel.title,
                systemImage: panel.systemImage,
                loading: panel.loading,
                error: panel.error,
                truncated: panel.truncated,
                emptyText: panel.emptyText,
                suggestions: panel.suggestions,
                onSelect: insertMention,
                onDismiss: {
                    dismissedMentionStart = activeMentionTrigger?.startOffset
                }
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                .padding([.horizontal, .top], 4)
            if planRequested {
                HStack(spacing: 3) {
                    Image(systemName: "list.bullet.clipboard")
                        .font(.jazSystem(9, weight: .semibold))
                    Text("Plan")
                        .font(.jazSystem(11, weight: .semibold))
                }
                .foregroundStyle(JazTheme.onPrimary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(JazTheme.primary))
                .transition(.scale.combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 2) {
                Menu {
                    AttachmentSourceButtons(source: $attachmentSource)
                    if offersPlan {
                        Toggle(isOn: $planRequested) {
                            Label("Plan Mode", systemImage: "list.bullet.clipboard")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.jazSystem(25, weight: .regular))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                // The menu opens upwards; keep the list in the order written.
                .menuOrder(.fixed)
                .accessibilityLabel(messaging != nil ? "Attach" : "Composer options")

                TextField(
                    placeholder,
                    text: $text,
                    axis: .vertical
                )
                .font(.jazSystem(16))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel(running ? "Queue a message" : placeholder)
                // Prose composer: keep native iOS text behaviour (autocorrect,
                // predictive/inline suggestions, smart punctuation, sentence
                // capitalisation). Identifier fields like search/URL still opt out.
                .textInputAutocapitalization(.sentences)
                .focused($focused)
                .lineLimit(1...6)
                .padding(.horizontal, 4)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
                .onChange(of: text) { _, value in
                    pruneMentionTokens(for: value)
                    if MentionCodec.activeTrigger(atEndOf: value)?.startOffset != dismissedMentionStart {
                        dismissedMentionStart = nil
                    }
                    persistDraft()
                }

                Button(action: startDictation) {
                    Image(systemName: "mic")
                        .font(.jazSystem(21, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(listeningElsewhere)
                .accessibilityLabel("Dictate")

                switch primaryAction {
                case .stop:
                    Button(action: onCancel) {
                        Image(systemName: stopping ? "ellipsis" : "square.fill")
                            .font(.jazSystem(12, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(JazTheme.ink))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(stopping)
                    .accessibilityLabel(stopping ? "Stopping" : "Stop")
                case .voice:
                    Button {
                        onVoice?()
                    } label: {
                        Image(systemName: "waveform")
                            .font(.jazSystem(18, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(JazTheme.ink))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(listeningElsewhere)
                    .accessibilityLabel("Voice mode")
                case .send:
                    Button(action: submitComposer) {
                        Image(systemName: running ? "text.badge.plus" : "arrow.up")
                            .font(.jazSystem(running ? 17 : 21, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(JazTheme.ink.opacity(sendDisabled ? 0.5 : 1)))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(sendDisabled)
                    .accessibilityHint(failedUpload ? "Retry or remove the file that did not upload" : "")
                    .sensoryFeedback(.impact(weight: .light), trigger: submissions)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(running ? "Queue message" : "Send message")
                    // Whether the draft can be steered is settled here, not in
                    // the menu: what an open menu reads ties it to every update
                    // of the streaming chat, which rebuilds it under the finger.
                    .contextMenu { [steerBlocked = textOnlySteer && !attachments.isEmpty] in
                        if running, let onSendNow {
                            Button("Send now", systemImage: "arrow.up") {
                                submit(via: onSendNow)
                            }
                            .disabled(steerBlocked)
                            Button("Add to queue", systemImage: "text.badge.plus", action: submitComposer)
                        }
                    }
                }
            }
            .animation(.easeOut(duration: 0.16), value: planRequested)
            .accessibilityHidden(isDictating)
            .opacity(isDictating ? 0 : 1)
            .overlay {
                if externalDictationActive, let botDictation {
                    ComposerDictationControls(
                        dictation: botDictation.recorder,
                        sending: botDictation.recording?.sending == true,
                        onCancel: botDictation.cancel,
                        onFinish: botDictation.stop,
                        onSend: {
                            botDictation.send { transcript in
                                onSend(transcript, false, [], replies?.draft?.reply)
                                withAnimation(MessageMotion.replyBar) { replies?.draft = nil }
                            }
                        }
                    )
                } else if dictation.phase != nil {
                    ComposerDictationControls(dictation: dictation)
                }
            }
        }
        .jazInputSurface()
    }

    private var normalizedFileRoot: String? {
        let root = fileRoot?.trimmed ?? ""
        return root.isEmpty ? nil : root
    }

    private var placeholder: String {
        if let messaging { return "Message \(messaging.name)" }
        return running ? "Queue a message…" : "Reply to jaz"
    }

    /// Plan mode belongs to agent threads; a bot or group is messaged.
    private var offersPlan: Bool {
        planAvailable && messaging == nil
    }

    /// A messaging chat mentions bots; a thread mentions skills, and files
    /// when it has a workspace.
    private var allowedMentionSigils: Set<Character> {
        if messaging != nil { return ["@"] }
        return normalizedFileRoot == nil ? ["$"] : ["@", "$"]
    }

    private var effectiveDraftKey: String {
        draftKey ?? sessionID
    }

    private var primaryAction: ComposerPrimaryAction {
        .resolve(running: running, hasContent: hasContent, voiceAvailable: onVoice != nil)
    }

    /// Start Dictation is recording to this chat; the unified composer surface hosts its controls.
    private var externalDictationActive: Bool {
        botDictation?.records(inChat: sessionID) == true
    }

    private var isDictating: Bool {
        externalDictationActive || dictation.phase != nil
    }

    /// One microphone: Start Dictation's recording keeps this composer's closed.
    private var listeningElsewhere: Bool {
        botDictation?.recording != nil
    }

    private func startDictation() {
        dictation.start { transcript in
            let updated = ComposerDictation.inserting(transcript, into: text)
            text = updated
            persistDraft(text: updated)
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
        !hasContent || failedUpload
    }

    private var currentFileIndex: WorkspaceFileIndex? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.indexes[normalizedFileRoot]
    }

    private var activeMentionTrigger: ActiveMentionTrigger? {
        guard focused else { return nil }
        guard let trigger = MentionCodec.activeTrigger(atEndOf: text, allowedSigils: allowedMentionSigils) else { return nil }
        if trigger.startOffset == dismissedMentionStart { return nil }
        return trigger
    }

    private var fileMentionLoading: Bool {
        guard let normalizedFileRoot else { return false }
        return workspaceFiles.loadingRoots.contains(normalizedFileRoot)
    }

    private var fileMentionError: String? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.errors[normalizedFileRoot]
    }

    /// What the active @ or $ suggests: bots in a messaging chat, otherwise
    /// skills or workspace files.
    private func mentionPanel(for trigger: ActiveMentionTrigger) -> MentionPanelContent {
        if let messaging {
            return MentionPanelContent(
                title: "Bots",
                systemImage: "at",
                emptyText: "No matching bots",
                suggestions: ComposerMentionSuggester.botSuggestions(bots: messaging.bots, trigger: trigger)
            )
        }
        if trigger.sigil == "$" {
            return MentionPanelContent(
                title: "Skills",
                systemImage: "sparkles",
                emptyText: "No matching skills",
                suggestions: skillSuggestions(for: trigger),
                loading: skillCatalog.isLoading,
                error: skillCatalog.error
            )
        }
        return MentionPanelContent(
            title: "Files",
            systemImage: "at",
            emptyText: "No matching files",
            suggestions: fileSuggestions(for: trigger),
            loading: fileMentionLoading,
            error: fileMentionError,
            truncated: currentFileIndex?.truncated == true
        )
    }

    private func skillSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        ComposerMentionSuggester.skillSuggestions(skills: skillCatalog.skills, trigger: trigger)
    }

    private func fileSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        ComposerMentionSuggester.fileSuggestions(index: currentFileIndex, trigger: trigger)
    }

    private func insertMention(_ suggestion: ComposerMentionSuggestion) {
        guard let trigger = activeMentionTrigger else { return }
        let next = MentionCodec.insert(suggestion.token, into: text, replacing: trigger)
        text = next
        mentionTokens[suggestion.token.display] = suggestion.token
        dismissedMentionStart = nil
        persistDraft()
        focused = true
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
            fileIndex: currentFileIndex,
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

private struct MentionPanelContent {
    var title: String
    var systemImage: String
    var emptyText: String
    var suggestions: [ComposerMentionSuggestion]
    var loading = false
    var error: String?
    var truncated = false
}

enum ComposerMentionKind: Hashable {
    case skill
    case file
    case directory
    case bot(BotAvatar)
}

struct ComposerMentionSuggestion: Identifiable, Hashable {
    var kind: ComposerMentionKind
    var label: String
    var detail: String?
    var badge: String?
    var match: FuzzyMatch
    var token: InlineMentionToken

    var id: String { token.display }
}

enum ComposerMentionSuggester {
    /// Bots to mention, best match first; the desktop lists up to six.
    static func botSuggestions(bots: [Bot], trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        let matches: [ComposerMentionSuggestion] = bots.compactMap { bot in
            let label = BotDirectory.mentionLabel(bot.name)
            guard !label.isEmpty, let match = FuzzyMatcher.match(query: trigger.query, candidate: label) else { return nil }
            return ComposerMentionSuggestion(
                kind: .bot(bot.avatar),
                label: label,
                detail: nil,
                badge: nil,
                match: match,
                token: InlineMentionToken(
                    display: "@\(label)",
                    expansion: MentionCodec.encode(sigil: "@", name: label, target: BotDirectory.target(for: bot.id))
                )
            )
        }
        return Array(matches.sorted(by: skillOrderedBefore).prefix(6))
    }

    static func skillSuggestions(skills: [SkillInfo], trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        var top: [ComposerMentionSuggestion] = []
        for skill in skills {
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: skill.name) else { continue }
            let token = InlineMentionToken(
                display: "$\(skill.name)",
                expansion: MentionCodec.encode(sigil: "$", name: skill.name, target: skill.path)
            )
            insert(
                ComposerMentionSuggestion(
                    kind: .skill,
                    label: skill.name,
                    detail: skill.description,
                    badge: nil,
                    match: match,
                    token: token
                ),
                into: &top,
                orderedBefore: skillOrderedBefore
            )
        }
        return top
    }

    static func fileSuggestions(index: WorkspaceFileIndex?, trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        guard let index, !index.root.isEmpty else { return [] }
        var top: [ComposerMentionSuggestion] = []
        for entry in index.entries {
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: entry.path) else { continue }
            let target = index.root.hasSuffix("/") ? "\(index.root)\(entry.path)" : "\(index.root)/\(entry.path)"
            let token = InlineMentionToken(
                display: "@\(entry.path)",
                expansion: MentionCodec.encode(sigil: "@", name: entry.path, target: target)
            )
            insert(
                ComposerMentionSuggestion(
                    kind: entry.dir ? .directory : .file,
                    label: entry.path,
                    detail: nil,
                    badge: entry.dir ? "dir" : nil,
                    match: match,
                    token: token
                ),
                into: &top,
                orderedBefore: fileOrderedBefore
            )
        }
        return top
    }

    nonisolated private static func insert(
        _ suggestion: ComposerMentionSuggestion,
        into top: inout [ComposerMentionSuggestion],
        orderedBefore: (ComposerMentionSuggestion, ComposerMentionSuggestion) -> Bool
    ) {
        let suggestionLimit = 20
        let index = top.firstIndex { orderedBefore(suggestion, $0) } ?? top.endIndex
        if index < suggestionLimit {
            top.insert(suggestion, at: index)
            if top.count > suggestionLimit {
                top.removeLast()
            }
        } else if top.count < suggestionLimit {
            top.append(suggestion)
        }
    }

    nonisolated private static func skillOrderedBefore(_ lhs: ComposerMentionSuggestion, _ rhs: ComposerMentionSuggestion) -> Bool {
        if lhs.match.score != rhs.match.score {
            return lhs.match.score > rhs.match.score
        }
        return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
    }

    nonisolated private static func fileOrderedBefore(_ lhs: ComposerMentionSuggestion, _ rhs: ComposerMentionSuggestion) -> Bool {
        if lhs.match.score != rhs.match.score {
            return lhs.match.score > rhs.match.score
        }
        let lhsKindRank = fileKindRank(lhs.kind)
        let rhsKindRank = fileKindRank(rhs.kind)
        if lhsKindRank != rhsKindRank {
            return lhsKindRank < rhsKindRank
        }
        let lhsDepth = lhs.label.filter { $0 == "/" }.count
        let rhsDepth = rhs.label.filter { $0 == "/" }.count
        if lhsDepth != rhsDepth {
            return lhsDepth < rhsDepth
        }
        if lhs.label.count != rhs.label.count {
            return lhs.label.count < rhs.label.count
        }
        return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
    }

    nonisolated private static func fileKindRank(_ kind: ComposerMentionKind) -> Int {
        switch kind {
        case .directory:
            return 0
        case .file:
            return 1
        case .skill, .bot:
            return 2
        }
    }
}

struct MentionSuggestionPanel: View {
    var title: String
    var systemImage: String
    var loading: Bool
    var error: String?
    var truncated: Bool
    var emptyText: String
    var suggestions: [ComposerMentionSuggestion]
    var onSelect: (ComposerMentionSuggestion) -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.jazSystem(12, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if truncated {
                    Text("limited")
                        .font(JazFont.ui(10, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(JazTheme.bg))
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.jazSystem(10, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(title.lowercased()) suggestions")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider().overlay(JazTheme.border)

            if loading && suggestions.isEmpty {
                SkeletonRows(count: 3)
                    .padding(10)
            } else if let error, suggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(JazTheme.danger)
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(2)
                }
                .padding(10)
            } else if suggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(JazTheme.ink3)
                    Text(emptyText)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
                .padding(10)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(suggestions) { suggestion in
                            Button {
                                onSelect(suggestion)
                            } label: {
                                MentionSuggestionRow(suggestion: suggestion)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 178)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
    }
}

private struct MentionSuggestionRow: View {
    var suggestion: ComposerMentionSuggestion

    var body: some View {
        HStack(spacing: 8) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.label)
                    .font(namesPath ? JazFont.mono(12) : JazFont.ui(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = suggestion.detail, !detail.isEmpty {
                    Text(detail)
                        .font(JazFont.ui(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let badge = suggestion.badge {
                Text(badge)
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(JazTheme.bg))
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: suggestion.detail?.isEmpty == false ? 42 : 32)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var icon: some View {
        switch suggestion.kind {
        case let .bot(avatar):
            BotFace(avatar: avatar, size: 18)
        case .skill:
            symbol("sparkles", color: JazTheme.primary)
        case .directory:
            symbol("folder", color: JazTheme.accent)
        case .file:
            symbol("doc.text", color: JazTheme.primary)
        }
    }

    private var namesPath: Bool {
        suggestion.kind == .file || suggestion.kind == .directory
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.jazSystem(13, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 18)
    }
}

struct MentionTokenChips: View {
    var tokens: [InlineMentionToken]
    var onRemove: (InlineMentionToken) -> Void

    var body: some View {
        if !tokens.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(tokens, id: \.display) { token in
                    HStack(spacing: 6) {
                        Image(systemName: systemImage(for: token))
                            .font(.jazSystem(11, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(width: 14)
                        Text(token.display)
                            .font(token.display.first == "@" && !Self.namesBot(token) ? JazFont.mono(11, weight: .medium) : JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            onRemove(token)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.jazSystem(9, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(JazTheme.surface2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(token.display)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 3)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(JazTheme.primarySoft))
                    .overlay(Capsule().strokeBorder(JazTheme.primary.opacity(0.24), lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func namesBot(_ token: InlineMentionToken) -> Bool {
        MentionCodec.decode(token.expansion).first?.mention?.botID != nil
    }

    private func systemImage(for token: InlineMentionToken) -> String {
        token.display.first == "$" ? "sparkles" : "at"
    }
}
