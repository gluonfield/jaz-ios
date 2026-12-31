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
    var dictation: ComposerDictation
    var isSending: Bool
    var cancelAction: () -> Void
    var onStop: () -> Void
    var onSend: () -> Void
    @State private var samples: [Double] = []

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(dictation: ComposerDictation) {
        self.dictation = dictation
        isSending = false
        cancelAction = dictation.cancel
        onStop = dictation.finish
        onSend = dictation.finishAndSend
    }

    init(botDictation: BotDictationStore, onSend: @escaping () -> Void) {
        self.dictation = botDictation.recorder
        isSending = botDictation.recording?.sending == true
        cancelAction = botDictation.cancel
        onStop = botDictation.stop
        self.onSend = onSend
    }

    private var label: String {
        if isSending || dictation.sendRequested {
            return "Sending…"
        }
        switch dictation.phase {
        case .transcribing:
            return "Transcribing…"
        default:
            return "Starting dictation…"
        }
    }

    var body: some View {
        let preview = dictation.partialText.trimmed
        VStack(alignment: .leading, spacing: 6) {
            if !preview.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        Text(preview)
                            .font(.jazSystem(15))
                            .foregroundStyle(JazTheme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("partial-end")
                    }
                    .frame(maxHeight: 68)
                    .onChange(of: preview) { _, _ in
                        proxy.scrollTo("partial-end", anchor: .bottom)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }
            HStack(spacing: 2) {
                Button(action: cancelAction) {
                    Image(systemName: "xmark")
                        .font(.jazSystem(16, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 34, height: 34)
                        .background(JazTheme.ink.opacity(0.1), in: Circle())
                        .frame(width: 44, height: InputSurface.compactRowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isSending)
                .accessibilityLabel("Cancel dictation")

                Group {
                    if dictation.phase == .recording {
                        meter
                    } else if dictation.phase == .downloading {
                        SpeechModelProgress(store: .shared)
                            .padding(.horizontal, 8)
                    } else {
                        Text(label)
                            .font(.jazSystem(15))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)

                if dictation.phase != .downloading { trailingActions }
            }
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        let sending = isSending || dictation.sendRequested
        if dictation.phase == .recording {
            Button(action: onStop) {
                Image(systemName: "square.fill")
                .font(.jazSystem(12, weight: .bold))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 34, height: 34)
                .background(JazTheme.ink.opacity(0.07), in: Circle())
                    .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(dictation.phase == .transcribing || sending)
            .accessibilityLabel("Stop and edit dictation")
        }

        Group {
            primaryCircleButton(
                active: dictation.phase == .recording,
                disabled: dictation.phase != .recording || sending,
                label: "Send dictation",
                action: onSend
            ) {
                if sending || dictation.phase != .recording {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.jazSystem(19, weight: .semibold))
                        .foregroundStyle(.white)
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
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.blue.opacity(active ? 1 : 0.65)))
                .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private var meter: some View {
        Canvas { context, size in
            let count = Int(size.width / 6)
            for index in 0..<count {
                let offset = samples.count - count + index
                let level = offset < 0 ? 0 : samples[offset]
                let height = 3 + CGFloat(min(1, level * 6)) * 23
                let rect = CGRect(x: CGFloat(index) * 6, y: (size.height - height) / 2, width: 3, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(JazTheme.ink2))
            }
        }
        .frame(height: 32)
        .task(id: reduceMotion) {
            samples = []
            while !Task.isCancelled && !reduceMotion {
                samples.append(dictation.level)
                if samples.count > 256 { samples.removeFirst() }
                try? await Task.sleep(for: .milliseconds(65))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
