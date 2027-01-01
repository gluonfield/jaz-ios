import SwiftUI

enum ComposerAction {
    case none
    case stop(stopping: Bool, () -> Void)
    case voice(enabled: Bool, () -> Void)
    case send(enabled: Bool, failedUpload: Bool, queue: (() -> Void)?, () -> Void)
}

struct ComposerBar<Options: View, Accessories: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SkillCatalogStore.self) private var skills
    @Environment(WorkspaceFileStore.self) private var files
    @Binding var draft: ComposerDraft
    var focus: FocusState<Bool>.Binding
    var placeholder: String
    @Binding var attachmentSource: AttachmentSource?
    var importingMedia: Bool
    var fileSource: WorkspaceFileSource?
    var bots: [Bot] = []
    var showsExtraOptions = false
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
            ZStack(alignment: .bottom) {
                if let recorder {
                    recorder.transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    inputRow.transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0), value: recorder != nil)
        }
        .jazInputSurface(compact: true)
        .composerPopover(mentionPanel) {
            dismissedMention = trigger?.startOffset
        }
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
        .task {
            await skills.load()
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Menu {
                Button("Camera", systemImage: "camera") { chooseSource(.camera) }
                Button("Photos", systemImage: "photo") { chooseSource(.photos) }
                Button("Files", systemImage: "paperclip") { chooseSource(.files) }
                Button("Plugins", systemImage: "powerplug", action: openPlugins)
                    .disabled(fieldDisabled)
            } label: {
                chromeIcon("plus", size: 22)
            }
            .menuStyle(.button)
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .disabled(importingMedia)
            .accessibilityLabel("Attach")
            .accessibilityIdentifier("composer-attach")

            TextField(placeholder, text: Binding(get: { draft.text }, set: { draft.edit($0) }), selection: $selection, axis: .vertical)
                .font(.jazSystem(16))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel(placeholder)
                .textInputAutocapitalization(.sentences)
                .focused(focus)
                .disabled(fieldDisabled)
                .lineLimit(1...(verticalSizeClass == .compact ? 2 : 6))
                .padding(.horizontal, 4)
                .padding(.vertical, 9)
                // A focused vertical field can keep its previous measured height
                // after a programmatic clear. Collapse in place without losing focus.
                .frame(
                    minHeight: InputSurface.compactRowHeight,
                    maxHeight: draft.text.isEmpty ? InputSurface.compactRowHeight : nil
                )

            if offersPlan || showsExtraOptions {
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
                .sensoryFeedback(.impact(weight: .light), trigger: submissions)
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
        let text = draft.text
        // SwiftUI can deliver a selection from the previous text value during an edit.
        func currentIndex(_ index: String.Index) -> String.Index? {
            if index == text.endIndex { return text.endIndex }
            return text.indices.first { $0 == index }
        }
        if let selection, case .selection(let range) = selection.indices,
           let start = currentIndex(range.lowerBound),
           let end = currentIndex(range.upperBound) {
            return start..<end
        }
        return text.endIndex..<text.endIndex
    }

    private var trigger: ActiveMentionTrigger? {
        // Menu presentation can move focus. Reuse an existing @query at the
        // caret even when the suggestion panel is temporarily hidden.
        let range = selectedRange
        guard range.isEmpty else { return nil }
        return MentionCodec.activeTrigger(in: draft.text, at: range.lowerBound)
    }

    private var openTrigger: ActiveMentionTrigger? {
        guard focus.wrappedValue, !fieldDisabled, recorder == nil,
              let trigger, trigger.startOffset != dismissedMention else { return nil }
        return trigger
    }

    private var mentionPanel: ComposerMentionPanel? {
        guard let trigger = openTrigger else { return nil }
        return ComposerMentionPanel(trigger: trigger, fileSource: fileSource, bots: bots, onSelect: insert)
    }

    private func chooseSource(_ source: AttachmentSource) {
        dismissedMention = trigger?.startOffset
        focus.wrappedValue = false
        attachmentSource = source
    }

    private func openPlugins() {
        guard !fieldDisabled else { return }
        dismissedMention = nil
        if trigger?.sigil != "@" {
            let range = selectedRange
            let prefix = draft.text[..<range.lowerBound]
            let suffix = draft.text[range.upperBound...]
            let leading = prefix.last?.isWhitespace == false ? " " : ""
            let trailing = suffix.first?.isWhitespace == false ? " " : ""
            let marker = String(prefix) + leading + "@"
            draft.edit(marker + trailing + suffix)
            placeCaret(at: marker.count)
        }
        focus.wrappedValue = true
    }

    private func insert(_ suggestion: ComposerMentionSuggestion) {
        guard let trigger = openTrigger else { return }
        let caret = draft.insert(suggestion.token, replacing: trigger)
        placeCaret(at: caret)
    }

    private func placeCaret(at offset: Int) {
        let text = draft.text
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: offset))
    }

    @ViewBuilder private var primaryButton: some View {
        switch action {
        case .none: EmptyView()
        case let .stop(stopping, stop):
            ComposerActionButton(icon: stopping ? "ellipsis" : "square.fill", size: 12, action: stop)
                .disabled(stopping)
                .accessibilityLabel(stopping ? "Stopping" : "Stop")
        case let .voice(enabled, start):
            ComposerActionButton(icon: "waveform", size: 18, action: start)
                .disabled(micDisabled || !enabled)
                .accessibilityLabel("Voice mode")
        case let .send(enabled, failed, queue, send):
            ComposerActionButton(icon: "arrow.up", size: 19, fill: .blue, ink: .white, queue: enabled ? queue : nil, action: send)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send message")
                .accessibilityHint(failed ? "Retry or remove the file that did not upload" : "")
        }
    }
}

struct ComposerActionButton: View {
    let icon: String
    let size: CGFloat
    var fill = JazTheme.ink
    var ink = JazTheme.bg
    var queue: (() -> Void)?
    let action: () -> Void

    var body: some View {
        let control = Button(action: action) {
            Image(systemName: icon)
                .font(.jazSystem(size, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 34, height: 34)
                .background(Circle().fill(fill))
                .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Rectangle())
        }
        if let queue {
            control
                .buttonStyle(QueueableSendStyle(queue: queue))
                .accessibilityAction(named: "Add to queue", queue)
        } else {
            control.buttonStyle(PressableButtonStyle())
        }
    }
}

/// One recognizer wins the press. A hold must never also send on finger-up.
private struct QueueableSendStyle: PrimitiveButtonStyle {
    let queue: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { press in
                switch press {
                case .first: queue()
                case .second: configuration.trigger()
                }
            })
            .accessibilityAction { configuration.trigger() }
    }
}
