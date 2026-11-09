import SwiftUI

/// Replaces the composer's row while dictating: cancel, progress, finish.
struct ComposerDictationControls: View {
    var dictation: ComposerDictation

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        switch dictation.phase {
        case .downloading:
            "Downloading speech model…"
        case .transcribing:
            "Transcribing…"
        default:
            "Starting dictation…"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: dictation.cancel) {
                Image(systemName: "xmark")
                    .font(.jazSystem(18, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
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

            Button(action: dictation.finish) {
                Group {
                    if dictation.phase == .recording {
                        Image(systemName: "square.fill")
                            .font(.jazSystem(12, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                    } else {
                        ProgressView()
                            .tint(JazTheme.bg)
                    }
                }
                .frame(width: 36, height: 36)
                .background(Circle().fill(JazTheme.ink))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(dictation.phase != .recording)
            .accessibilityLabel("Finish dictation")
        }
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
