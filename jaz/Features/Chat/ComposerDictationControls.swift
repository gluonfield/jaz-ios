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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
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

    private var accentBlue: Color {
        scheme == .dark ? Color(red: 0.42, green: 0.73, blue: 1) : Color.blue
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
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(spacing: 2) {
                if !isSending {
                    ComposerActionButton(icon: "xmark", size: 15, fill: .clear, ink: JazTheme.ink, action: cancelAction)
                        .accessibilityLabel(phase == .downloading ? "Cancel download" : "Cancel dictation")
                }
                switch phase {
                case .recording:
                    DictationMeter(dictation: dictation)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    ComposerActionButton(
                        icon: "square.fill",
                        size: 12,
                        fill: Color.blue.opacity(scheme == .dark ? 0.22 : 0.12),
                        ink: accentBlue,
                        action: onStop
                    )
                    .accessibilityLabel("Stop and edit dictation")
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                    ComposerActionButton(icon: "arrow.up", size: 19, fill: .blue, ink: .white, action: onSend)
                        .background {
                            if !reduceMotion && scenePhase == .active && !isSending && !sendRequested {
                                DictationPulseRing()
                            }
                        }
                        .accessibilityLabel("Send dictation")
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                case .downloading:
                    LanguageDownloadProgress(store: .shared)
                        .padding(.horizontal, 10)
                        .transition(.opacity)
                default:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(accentBlue)
                        Text(label)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentBlue)
                            .liveShimmer(active: !reduceMotion, color: accentBlue)
                    }
                    .frame(maxWidth: .infinity, minHeight: InputSurface.compactRowHeight)
                    .padding(.trailing, isSending ? 0 : 44)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0), value: phase)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: preview.text.isEmpty)
        .sensoryFeedback(.impact(weight: .light), trigger: isSending || sendRequested)
    }
}

private struct DictationPulseRing: View {
    @State private var expanded = false

    var body: some View {
        Circle()
            .fill(Color.blue.opacity(0.32))
            .frame(width: 34, height: 34)
            .scaleEffect(expanded ? 1.3 : 0.95)
            .opacity(expanded ? 0 : 0.52)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 2.1).repeatForever(autoreverses: false)) {
                    expanded = true
                }
            }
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
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: preview)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(preview.text)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
