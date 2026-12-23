import SwiftUI

enum ComposerAction {
    case none
    case stop(stopping: Bool, () -> Void)
    case voice(enabled: Bool, () -> Void)
    case send(enabled: Bool, failedUpload: Bool, queue: (() -> Void)?, () -> Void)
}

struct ComposerBar<Options: View, Accessories: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(PluginStore.self) private var plugins: PluginStore?
    @Environment(SkillCatalogStore.self) private var skills
    @Environment(WorkspaceFileStore.self) private var files
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var placeholder: String
    @Binding var attachmentSource: AttachmentSource?
    var importingMedia: Bool
    @Binding var mentionTokens: [String: InlineMentionToken]
    var fileSource: ComposerFileSource?
    var bots: [Bot] = []
    var optionsAvailable: Bool
    @Binding var planRequested: Bool
    var offersPlan: Bool
    var action: ComposerAction
    var recorder: ComposerDictationControls?
    var micDisabled: Bool
    var fieldDisabled = false
    var submissions = 0
    var onRecord: () -> Void
    @ViewBuilder var options: () -> Options
    @ViewBuilder var accessories: () -> Accessories

    @State private var sourcesOpen = false
    @State private var selection: TextSelection?
    @State private var dismissedMention: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            accessories()
            if importingMedia {
                ProgressView("Adding photos and videos…")
                    .font(.footnote)
                    .padding(.horizontal, 8)
            }
            if offersPlan && planRequested {
                Label("Plan", systemImage: "list.bullet.clipboard")
                    .font(.jazSystem(11, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(JazTheme.primary))
            }
            if let recorder { recorder } else { inputRow }
        }
        .jazInputSurface(compact: true)
        .composerPopover(
            sources: sourcesOpen && recorder == nil ? chooseSource : nil,
            mentions: sourcesOpen ? nil : mentionPanel,
            dismiss: dismissPopover
        )
        .onChange(of: trigger?.startOffset) { _, offset in
            if offset != dismissedMention { dismissedMention = nil }
        }
        .onChange(of: focus.wrappedValue) { _, focused in
            if !focused { dismissedMention = nil }
        }
        .task(id: fileSource) {
            if let fileSource, case .workspace = fileSource {
                await files.load(fileSource)
            }
        }
        .task(id: fileSourceWithOpenPicker) {
            if let source = fileSourceWithOpenPicker {
                await files.load(source, force: true)
            }
        }
        .task(id: openTrigger?.sigil) {
            let at = openTrigger?.sigil == "@"
            async let catalog: Void = skills.load(force: openTrigger != nil)
            if at { await plugins?.refresh() }
            await catalog
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Button {
                sourcesOpen.toggle()
            } label: {
                chromeIcon("plus", size: 22)
            }
            .buttonStyle(.plain)
            .disabled(importingMedia)
            .accessibilityLabel("Attach")
            .accessibilityIdentifier("composer-attach")

            TextField(placeholder, text: $text, selection: $selection, axis: .vertical)
                .font(.jazSystem(16))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel(placeholder)
                .textInputAutocapitalization(.sentences)
                .focused(focus)
                .disabled(fieldDisabled)
                .lineLimit(1...(verticalSizeClass == .compact ? 2 : 6))
                .padding(.horizontal, 4)
                .padding(.vertical, 9)
                .frame(minHeight: InputSurface.compactRowHeight)

            if optionsAvailable {
                Menu {
                    if offersPlan {
                        Toggle(isOn: $planRequested) {
                            Label("Plan Mode", systemImage: "list.bullet.clipboard")
                        }
                    }
                    options()
                } label: {
                    chromeIcon("ellipsis", size: 17)
                }
                .menuStyle(.button)
                .accessibilityLabel("Composer options")
            }
            ComposerRecordButton {
                focus.wrappedValue = false
                onRecord()
            }
            .disabled(micDisabled)
            primaryButton
        }
    }

    private func chromeIcon(_ icon: String, size: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.jazSystem(size))
            .foregroundStyle(JazTheme.ink)
            .frame(width: 44, height: InputSurface.compactRowHeight)
            .contentShape(Rectangle())
    }

    private var selectedRange: Range<String.Index> {
        if let selection, case .selection(let range) = selection.indices,
           text.startIndex <= range.lowerBound, range.upperBound <= text.endIndex {
            return range
        }
        return text.endIndex..<text.endIndex
    }

    private var trigger: ActiveMentionTrigger? {
        guard focus.wrappedValue, !fieldDisabled, recorder == nil, selectedRange.isEmpty else { return nil }
        return MentionCodec.activeTrigger(in: text, at: selectedRange.lowerBound)
    }

    private var openTrigger: ActiveMentionTrigger? {
        guard let trigger, trigger.startOffset != dismissedMention, !sourcesOpen else { return nil }
        return trigger
    }

    private var fileSourceWithOpenPicker: ComposerFileSource? {
        guard openTrigger?.sigil == "@", let fileSource, case .project = fileSource else { return nil }
        return fileSource
    }

    private var mentionPanel: ComposerMentionPanel? {
        guard let trigger = openTrigger else { return nil }
        var suggestions = ComposerMentionSuggester.skillSuggestions(skills: skills.skills, trigger: trigger)
        var loading = skills.isLoading
        var error = skills.error
        var truncated = false
        if trigger.sigil == "@" {
            let index = fileSource.flatMap { files.indexes[$0] }
            suggestions = ComposerMentionSuggester.botSuggestions(bots: bots, trigger: trigger)
                + ComposerMentionSuggester.pluginSuggestions(plugins: plugins?.catalog ?? [], trigger: trigger)
                + suggestions
                + ComposerMentionSuggester.fileSuggestions(index: index, trigger: trigger)
            if !trigger.query.isEmpty {
                suggestions.sort(by: ComposerMentionSuggester.orderedBefore)
            }
            loading = loading || plugins?.loading == true || fileSource.map(files.loading.contains) == true
            error = error ?? plugins?.loadError ?? fileSource.flatMap { files.errors[$0] }
            truncated = index?.truncated == true
        }
        return ComposerMentionPanel(
            sigil: trigger.sigil, loading: loading, error: error, truncated: truncated,
            suggestions: suggestions, onSelect: insert
        )
    }

    private func chooseSource(_ entry: ComposerSourceMenu.Entry) {
        sourcesOpen = false
        if let source = entry.source {
            dismissedMention = trigger?.startOffset
            focus.wrappedValue = false
            attachmentSource = source
        } else {
            openPlugins()
        }
    }

    private func openPlugins() {
        guard !fieldDisabled else { return }
        dismissedMention = nil
        if trigger?.sigil != "@" {
            let range = selectedRange
            let prefix = text[..<range.lowerBound]
            let suffix = text[range.upperBound...]
            let leading = prefix.last?.isWhitespace == false ? " " : ""
            let trailing = suffix.first?.isWhitespace == false ? " " : ""
            let marker = String(prefix) + leading + "@"
            setText(marker + trailing + suffix, caret: marker.count)
        }
        focus.wrappedValue = true
    }

    private func dismissPopover() {
        if sourcesOpen {
            sourcesOpen = false
        } else {
            dismissedMention = trigger?.startOffset
        }
    }

    private func insert(_ suggestion: ComposerMentionSuggestion) {
        guard let trigger = openTrigger else { return }
        let token = MentionCodec.distinctDisplay(for: suggestion.token, among: mentionTokens)
        let result = MentionCodec.replacingQuery(in: text, trigger: trigger, with: token.display)
        mentionTokens[token.display] = token
        setText(result.text, caret: result.caret)
    }

    private func setText(_ value: String, caret: Int) {
        text = value
        selection = TextSelection(insertionPoint: value.index(value.startIndex, offsetBy: caret))
    }

    @ViewBuilder private var primaryButton: some View {
        switch action {
        case .none: EmptyView()
        case let .stop(stopping, stop):
            button(stopping ? "ellipsis" : "square.fill", size: 12, action: stop)
                .disabled(stopping)
                .accessibilityLabel(stopping ? "Stopping" : "Stop")
        case let .voice(enabled, start):
            button("waveform", size: 18, action: start)
                .disabled(micDisabled || !enabled)
                .accessibilityLabel("Voice mode")
        case let .send(enabled, failed, queue, send):
            button("arrow.up", size: 19, fill: .blue, ink: .white, action: send)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
                .accessibilityHint(failed ? "Retry or remove the file that did not upload" : "")
                .sensoryFeedback(.impact(weight: .light), trigger: submissions)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send message")
                .contextMenu {
                    if let queue { Button("Add to queue", systemImage: "text.badge.plus", action: queue) }
                }
        }
    }

    private func button(_ icon: String, size: CGFloat, fill: Color = JazTheme.ink,
                        ink: Color = JazTheme.bg, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.jazSystem(size, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 34, height: 34)
                .background(Circle().fill(fill))
                .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}
