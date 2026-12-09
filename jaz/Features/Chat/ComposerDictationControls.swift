import SwiftUI

struct ComposerRecordButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mic")
                .font(.jazSystem(21, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 44, height: 44)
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

/// Replaces the composer's row while dictating: cancel, live meter/status, and finish
/// (plus direct send when hosting a background bot dictation inside the same surface).
struct ComposerDictationControls: View {
    enum Mode {
        /// In-composer dictation: cancel or finish into the text field.
        case draft
        /// Background bot dictation hosted in the composer: cancel, stop into draft, or send.
        case bot(sending: Bool, onCancel: () -> Void, onStop: () -> Void, onSend: () -> Void)
    }

    var dictation: ComposerDictation
    var mode: Mode = .draft

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(dictation: ComposerDictation, mode: Mode = .draft) {
        self.dictation = dictation
        self.mode = mode
    }

    init(botDictation: BotDictationStore, onSend: @escaping () -> Void) {
        self.dictation = botDictation.recorder
        self.mode = .bot(
            sending: botDictation.recording?.sending == true,
            onCancel: botDictation.cancel,
            onStop: botDictation.stop,
            onSend: onSend
        )
    }

    private var isSending: Bool {
        if case let .bot(sending, _, _, _) = mode {
            return sending
        }
        return false
    }

    private var cancelAction: () -> Void {
        switch mode {
        case .draft: dictation.cancel
        case let .bot(_, onCancel, _, _): onCancel
        }
    }

    private var label: String {
        if isSending {
            return "Sending…"
        }
        switch dictation.phase {
        case .downloading:
            return "Downloading speech model…"
        case .transcribing:
            return "Transcribing…"
        default:
            return "Starting dictation…"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: cancelAction) {
                Image(systemName: "xmark")
                    .font(.jazSystem(18, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(isSending)
            .accessibilityLabel("Cancel dictation")

            Group {
                if dictation.phase == .recording {
                    meter
                } else {
                    Text(label)
                        .font(.jazSystem(15))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)

            trailingActions
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        switch mode {
        case .draft:
            primaryCircleButton(
                active: true,
                disabled: dictation.phase != .recording,
                label: "Finish dictation",
                action: dictation.finish
            ) {
                if dictation.phase == .recording {
                    Image(systemName: "square.fill")
                        .font(.jazSystem(12, weight: .bold))
                        .foregroundStyle(JazTheme.bg)
                } else {
                    ProgressView()
                        .tint(JazTheme.bg)
                }
            }
        case let .bot(sending, _, onStop, onSend):
            Button(action: onStop) {
                Group {
                    if dictation.phase == .transcribing, !sending {
                        ProgressView()
                            .tint(JazTheme.ink)
                    } else {
                        Image(systemName: "square.fill")
                            .font(.jazSystem(14, weight: .bold))
                            .foregroundStyle(JazTheme.ink)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(dictation.phase == .transcribing || sending)
            .accessibilityLabel("Stop dictation")

            primaryCircleButton(
                active: dictation.phase == .recording || sending,
                disabled: dictation.phase != .recording,
                label: "Send dictation",
                action: onSend
            ) {
                if sending {
                    ProgressView()
                        .tint(JazTheme.bg)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.jazSystem(21, weight: .bold))
                        .foregroundStyle(JazTheme.bg)
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: sending)
        }
    }

    private func primaryCircleButton<Content: View>(
        active: Bool,
        disabled: Bool,
        label: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .frame(width: 36, height: 36)
                .background(Circle().fill(JazTheme.ink.opacity(active ? 1 : 0.5)))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private var meter: some View {
        HStack(spacing: 3) {
            ForEach(0..<9, id: \.self) { index in
                Capsule()
                    .fill(JazTheme.ink)
                    .frame(width: 3, height: 4 + min(1, dictation.level * 6) * CGFloat(24 - abs(4 - index) * 4))
            }
        }
        .frame(height: 32)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: dictation.level)
        .accessibilityLabel("Listening")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
