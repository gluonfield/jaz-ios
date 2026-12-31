import SwiftUI

struct ComposerRecordButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mic")
                .font(.jazSystem(21, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Record dictation")
    }
}

extension View {
    func composerDictationError(_ dictation: ComposerDictation) -> some View {
        alert("Could not dictate", isPresented: Binding(
            get: { dictation.error != nil },
            set: { if !$0 { dictation.error = nil } }
        )) {
            Button("OK", role: .cancel) { dictation.error = nil }
        } message: {
            Text(dictation.error ?? "")
        }
    }
}

/// One recording strip for composer and background bot dictation.
struct ComposerDictationControls: View {
    let dictation: ComposerDictation
    // Freeze the outgoing text and status during the transition back to the draft.
    private let preview: DictationPreview
    private let phase: ComposerDictation.Phase?
    private let sendRequested: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isSending: Bool
    var cancelAction: () -> Void
    var onStop: () -> Void
    var onSend: () -> Void
    @ScaledMetric(relativeTo: .body) private var previewHeight: CGFloat = 68

    init(dictation: ComposerDictation) {
        self.dictation = dictation
        preview = dictation.preview
        phase = dictation.phase
        sendRequested = dictation.sendRequested
        isSending = false
        cancelAction = dictation.cancel
        onStop = dictation.finish
        onSend = dictation.finishAndSend
    }

    init(botDictation: BotDictationStore, onSend: @escaping () -> Void) {
        self.init(dictation: botDictation.recorder)
        isSending = botDictation.recording?.sending == true
        cancelAction = botDictation.cancel
        onStop = botDictation.stop
        self.onSend = onSend
    }

    private var label: String {
        if isSending || sendRequested {
            return "Sending…"
        }
        switch phase {
        case .transcribing:
            return "Transcribing…"
        default:
            return "Starting…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !preview.text.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    DictationPreviewText(preview: preview)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                .frame(maxHeight: previewHeight)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .transition(.opacity)
            }
            HStack(spacing: 2) {
                if !isSending {
                    ComposerActionButton(icon: "xmark", size: 15, fill: .clear, ink: JazTheme.ink, action: cancelAction)
                        .accessibilityLabel(phase == .downloading ? "Cancel download" : "Cancel dictation")
                }
                switch phase {
                case .recording:
                    DictationMeter(dictation: dictation)
                        .transition(.opacity)
                    ComposerActionButton(icon: "square.fill", size: 12, action: onStop)
                        .accessibilityLabel("Stop and edit dictation")
                    ComposerActionButton(icon: "arrow.up", size: 19, fill: .blue, ink: .white, action: onSend)
                        .accessibilityLabel("Send dictation")
                case .downloading:
                    LanguageDownloadProgress(store: .shared)
                        .padding(.horizontal, 10)
                default:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(label).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: InputSurface.compactRowHeight)
                    .padding(.trailing, isSending ? 0 : 44)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: phase)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: preview.text.isEmpty)
        .sensoryFeedback(.impact(weight: .light), trigger: isSending || sendRequested)
    }
}

struct DictationPreview: Equatable {
    let text: String
    let ending: String
    var prefix: String { String(text.dropLast(ending.count)) }

    init(text: String = "", ending: String = "", previous: String = "") {
        self.text = text.trimmed
        let suffix = ending.trimmed
        // Only tint the changed part of the recognizer's open phrase, never a committed word.
        let unchanged = self.text.commonPrefix(with: previous)
        let changed = self.text.dropFirst(unchanged.count)
        self.ending = self.text.hasSuffix(suffix) ? String(changed.suffix(suffix.count)).trimmed : ""
    }
}

private struct DictationPreviewText: View {
    let preview: DictationPreview
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let blue = scheme == .dark ? Color(red: 0.42, green: 0.73, blue: 1) : Color(red: 0.04, green: 0.34, blue: 0.76)
        let prefix = Text(verbatim: preview.prefix)
        let ending = Text(verbatim: preview.ending)
        // Identical wrapping in both layers. Only the revisable words crossfade.
        Text("\(prefix)\(ending.foregroundStyle(.clear))")
            .foregroundStyle(JazTheme.ink)
            .overlay(alignment: .topLeading) {
                Text("\(prefix.foregroundStyle(.clear))\(ending.foregroundStyle(blue))")
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: preview)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(preview.text)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
