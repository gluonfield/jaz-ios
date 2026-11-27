import SwiftUI

/// A bot's recording in place of its composer: stop, how long it has run
/// beside the live level, and send.
struct DictationBar: View {
    var dictation: BotDictationStore
    var onSend: () -> Void

    @State private var stoppedAt: Date?

    private var phase: ComposerDictation.Phase? {
        dictation.dictation.phase
    }

    private var recording: Bool {
        phase == .recording
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: dictation.stop) {
                Group {
                    if phase == .transcribing, dictation.ending != .send {
                        ProgressView()
                            .tint(JazTheme.ink)
                    } else {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(JazTheme.ink)
                            .frame(width: 16, height: 16)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
            }
            .buttonStyle(PressableButtonStyle())
            .glassEffect(.regular.interactive(), in: Capsule())
            .disabled(phase == .transcribing)
            .accessibilityLabel("Stop dictation")

            progress
                .fixedSize()
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity)
                .glassEffect(.regular, in: Capsule())

            Button(action: onSend) {
                Group {
                    if dictation.ending == .send {
                        ProgressView()
                            .tint(JazTheme.bg)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.jazSystem(20, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Capsule().fill(JazTheme.ink.opacity(recording || dictation.ending == .send ? 1 : 0.5)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!recording)
            .sensoryFeedback(.impact(weight: .light), trigger: dictation.ending == .send)
            .accessibilityLabel("Send dictation")
        }
        .frame(height: 50)
        .onChange(of: recording) { _, recording in
            stoppedAt = recording ? nil : .now
        }
    }

    @ViewBuilder
    private var progress: some View {
        if let startedAt = dictation.recording?.startedAt {
            HStack(spacing: 10) {
                Text(timerInterval: startedAt...Date.distantFuture, pauseTime: stoppedAt, countsDown: false)
                    .font(.jazSystem(20, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(JazTheme.ink)
                    .accessibilityLabel("Recording time")
                DictationLevelBars(level: dictation.dictation.level)
            }
        } else {
            Text(phase == .downloading ? "Downloading…" : "Starting…")
                .font(.jazSystem(15))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
        }
    }
}

/// The last moments of the microphone's level, newest on the right.
private struct DictationLevelBars: View {
    var level: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var levels = Array(repeating: 0.0, count: 10)

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(JazTheme.ink3)
                    .frame(width: 2.5, height: 5 + 15 * levels[index])
            }
        }
        .frame(height: 20)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: levels)
        .onChange(of: level) { _, level in
            levels.removeFirst()
            // Speech sits low in the meter's range; lift it so quiet words still show.
            levels.append(pow(min(1, level * 6), 0.7))
        }
        .accessibilityLabel("Listening")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
