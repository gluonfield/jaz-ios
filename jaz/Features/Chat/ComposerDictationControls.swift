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
    @ScaledMetric(relativeTo: .body) private var previewHeight: CGFloat = 68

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
            return "Starting…"
        }
    }

    var body: some View {
        let preview = dictation.partialText.trimmed
        VStack(alignment: .leading, spacing: 4) {
            if !preview.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(preview)
                        .font(.body)
                        .foregroundStyle(JazTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                .frame(maxHeight: previewHeight)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            HStack(spacing: 2) {
                if !isSending {
                    ComposerActionButton(icon: "xmark", size: 15, fill: .clear, ink: JazTheme.ink, action: cancelAction)
                        .accessibilityLabel(dictation.phase == .downloading ? "Cancel download" : "Cancel dictation")
                }
                switch dictation.phase {
                case .recording:
                    DictationMeter(dictation: dictation)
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
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isSending || dictation.sendRequested)
    }
}

private struct DictationMeter: View {
    let dictation: ComposerDictation
    @State private var samples: [Double] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
