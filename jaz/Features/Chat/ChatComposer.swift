// Chat composer: the message input, mention suggestion UI, draft/mention
// chips, and the flow layout they rely on. Extracted from the former
// TranscriptComponents grab-bag.

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatComposer: View {
    @Environment(AppPreferences.self) private var preferences
    @Environment(WorkspaceFileStore.self) private var workspaceFiles
    @Environment(SkillCatalogStore.self) private var skillCatalog
    var sessionID: String
    var fileRoot: String?
    var running: Bool
    var stopping: Bool = false
    var planAvailable: Bool = true
    var draftKey: String? = nil
    var horizontalPadding: CGFloat = 12
    var topPadding: CGFloat = 4
    var onSend: (String, Bool, [AttachmentUpload]) -> Void
    var onVoice: (() -> Void)? = nil
    var onCancel: () -> Void

    @State private var text = ""
    @State private var planRequested = false
    @State private var attachments: [AttachmentUpload] = []
    @State private var importingFiles = false
    @State private var pickingPhotos = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var dropTargeted = false
    @State private var importError: String?
    @State private var attachmentDraftID = UUID()
    @State private var pickerDraftID: UUID?
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var dismissedMentionStart: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            DraftAttachmentChips(attachments: attachments, onRemove: removeAttachment)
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
        .fileImporter(
            isPresented: $importingFiles,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $selectedPhotos, matching: .images)
        .onChange(of: selectedPhotos) { _, items in
            handlePhotoSelection(items)
        }
        .alert("Could not attach file", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .onAppear {
            restoreDraft()
        }
        .onChange(of: effectiveDraftKey) { _, _ in
            attachmentDraftID = UUID()
            planRequested = false
            attachments = []
            selectedPhotos = []
            importingFiles = false
            pickingPhotos = false
            pickerDraftID = nil
            dropTargeted = false
            dismissedMentionStart = nil
            importError = nil
            restoreDraft()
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
            MentionSuggestionPanel(
                title: trigger.sigil == "$" ? "Skills" : "Files",
                systemImage: trigger.sigil == "$" ? "sparkles" : "at",
                loading: trigger.sigil == "$" ? skillCatalog.isLoading : fileMentionLoading,
                error: trigger.sigil == "$" ? skillCatalog.error : fileMentionError,
                truncated: trigger.sigil == "@" && currentFileIndex?.truncated == true,
                emptyText: trigger.sigil == "$" ? "No matching skills" : "No matching files",
                suggestions: mentionSuggestionItems,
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
                    Button {
                        pickerDraftID = attachmentDraftID
                        importingFiles = true
                    } label: {
                        Label("Attach file", systemImage: "paperclip")
                    }
                    Button {
                        pickerDraftID = attachmentDraftID
                        pickingPhotos = true
                    } label: {
                        Label("Attach image", systemImage: "photo")
                    }
                    if planAvailable {
                        Toggle(isOn: $planRequested) {
                            Label("Plan mode", systemImage: "list.bullet.clipboard")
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
                .accessibilityLabel("Composer options")

                TextField(
                    running ? "Queue a message…" : "Reply to jaz",
                    text: $text,
                    axis: .vertical
                )
                .font(.jazSystem(18))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel(running ? "Queue a message" : "Reply to jaz")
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

                if let onVoice {
                    Button(action: onVoice) {
                        Image(systemName: "waveform")
                            .font(.jazSystem(21, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(stopping)
                    .accessibilityLabel("Voice mode")
                }

                if showStopButton {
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
                } else {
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
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(running ? "Queue message" : "Send message")
                }
            }
            .animation(.easeOut(duration: 0.16), value: planRequested)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
    }

    private var normalizedFileRoot: String? {
        let root = fileRoot?.trimmed ?? ""
        return root.isEmpty ? nil : root
    }

    private var effectiveDraftKey: String {
        draftKey ?? sessionID
    }

    private var showStopButton: Bool {
        running && text.trimmed.isEmpty
    }

    private var sendDisabled: Bool {
        text.trimmed.isEmpty
    }

    private var currentFileIndex: WorkspaceFileIndex? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.indexes[normalizedFileRoot]
    }

    private var activeMentionTrigger: ActiveMentionTrigger? {
        guard focused else { return nil }
        let allowedSigils: Set<Character> = normalizedFileRoot == nil ? ["$"] : ["@", "$"]
        guard let trigger = MentionCodec.activeTrigger(atEndOf: text, allowedSigils: allowedSigils) else { return nil }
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

    private var mentionSuggestionItems: [ComposerMentionSuggestion] {
        guard let trigger = activeMentionTrigger else { return [] }
        switch trigger.sigil {
        case "$":
            return skillSuggestions(for: trigger)
        case "@":
            return fileSuggestions(for: trigger)
        default:
            return []
        }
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

    private func removeAttachment(_ id: AttachmentUpload.ID) {
        attachments.removeAll { $0.id == id }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard pickerDraftID == attachmentDraftID else { return }
        do {
            let urls = try result.get()
            let loaded = try urls.map(loadAttachment)
            attachments.append(contentsOf: loaded)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func handlePhotoSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, pickerDraftID == attachmentDraftID else { return }
        let draftID = attachmentDraftID
        Task {
            do {
                let loaded = try await AttachmentUploadLoader.loadPhotos(items)
                guard attachmentDraftID == draftID else { return }
                attachments.append(contentsOf: loaded)
            } catch {
                guard attachmentDraftID == draftID else { return }
                importError = error.localizedDescription
            }
            selectedPhotos = []
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { AttachmentUploadLoader.canLoadDroppedFile(from: $0) }
        guard !fileProviders.isEmpty else { return false }
        let draftID = attachmentDraftID
        Task {
            do {
                let loaded = try await AttachmentUploadLoader.loadDroppedFiles(from: fileProviders)
                guard attachmentDraftID == draftID else { return }
                attachments.append(contentsOf: loaded)
            } catch {
                guard attachmentDraftID == draftID else { return }
                importError = error.localizedDescription
            }
        }
        return true
    }

    private func loadAttachment(from url: URL) throws -> AttachmentUpload {
        try AttachmentUploadLoader.load(from: url)
    }

    private func submitComposer() {
        guard !sendDisabled else { return }
        let outgoing = MentionCodec.expandMentions(
            in: text.trimmed,
            insertedTokens: mentionTokens,
            fileIndex: currentFileIndex,
            skills: skillCatalog.skills
        )
        guard !outgoing.isEmpty else { return }
        let outgoingAttachments = attachments
        onSend(outgoing, planAvailable && planRequested, outgoingAttachments)
        text = ""
        attachments = []
        mentionTokens = [:]
        planRequested = false
        preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: effectiveDraftKey)
    }

    private func restoreDraft() {
        let draft = preferences.composerDraft(for: effectiveDraftKey)
        mentionTokens = draft.tokens
        text = draft.text
    }

    private func persistDraft() {
        preferences.setDraft(
            ComposerDraft(text: text, tokens: mentionTokens),
            for: effectiveDraftKey
        )
    }
}

enum ComposerMentionKind: Hashable {
    case skill
    case file
    case directory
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
        case .skill:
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
            Image(systemName: icon)
                .font(.jazSystem(13, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.label)
                    .font(suggestion.kind == .skill ? JazFont.ui(12, weight: .medium) : JazFont.mono(12))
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

    private var icon: String {
        switch suggestion.kind {
        case .skill: "sparkles"
        case .directory: "folder"
        case .file: "doc.text"
        }
    }

    private var iconColor: Color {
        switch suggestion.kind {
        case .directory: JazTheme.accent
        case .skill, .file: JazTheme.primary
        }
    }
}

struct DraftAttachmentChips: View {
    var attachments: [AttachmentUpload]
    var onRemove: (AttachmentUpload.ID) -> Void

    var body: some View {
        if !attachments.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(attachments) { attachment in
                    HStack(spacing: 5) {
                        Image(systemName: "doc")
                            .font(.jazSystem(11, weight: .medium))
                            .foregroundStyle(JazTheme.primary)
                        Text(attachment.name)
                            .font(JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                        Text(formatSize(attachment.size))
                            .font(JazFont.ui(10))
                            .foregroundStyle(JazTheme.ink3)
                        Button {
                            onRemove(attachment.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.jazSystem(9, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(JazTheme.surface2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(attachment.name)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(JazTheme.surface))
                    .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                            .font(token.display.first == "@" ? JazFont.mono(11, weight: .medium) : JazFont.ui(11, weight: .medium))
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

    private func systemImage(for token: InlineMentionToken) -> String {
        token.display.first == "$" ? "sparkles" : "at"
    }
}
