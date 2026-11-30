import SwiftUI

/// Replaces the composer's row while dictating: cancel, live meter/status, and finish
/// (plus direct send when hosting a background bot dictation inside the same surface).
struct ComposerDictationControls: View {
    var dictation: ComposerDictation
    var sending: Bool = false
    var onCancel: (() -> Void)? = nil
    var onFinish: (() -> Void)? = nil
    var onSend: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        if sending {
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
            Button(action: { (onCancel ?? dictation.cancel)() }) {
                Image(systemName: "xmark")
                    .font(.jazSystem(18, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(sending)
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

            if let onSend {
                Button(action: { (onFinish ?? dictation.finish)() }) {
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

                Button(action: onSend) {
                    Group {
                        if sending {
                            ProgressView()
                                .tint(JazTheme.bg)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.jazSystem(21, weight: .bold))
                                .foregroundStyle(JazTheme.bg)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(JazTheme.ink.opacity(dictation.phase == .recording || sending ? 1 : 0.5)))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(dictation.phase != .recording)
                .sensoryFeedback(.impact(weight: .light), trigger: sending)
                .accessibilityLabel("Send dictation")
            } else {
                Button(action: { (onFinish ?? dictation.finish)() }) {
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
