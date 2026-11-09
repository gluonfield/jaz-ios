import SwiftUI

/// Moves while the microphone is open and swells with the user's voice.
/// Lies flat while muted and is hidden when no call is capturing.
struct LiveVoiceCaptureWave: View {
    var voice: LiveVoiceSession

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let layers: [(cycles: Double, speed: Double, height: Double, opacity: Double)] = [
        (2, 3.4, 1, 0.95),
        (3, -2.6, 0.7, 0.5),
        (1.4, 2, 0.45, 0.3),
    ]

    private var capturing: Bool {
        voice.phase == .listening && !voice.muted
    }

    /// Stays above zero while capturing, so silence still reads as an open microphone.
    private var amplitude: Double {
        capturing ? 0.18 + 0.82 * pow(voice.microphoneLevel, 0.6) : 0
    }

    private var visibility: Double {
        guard voice.phase == .listening else { return 0 }
        return voice.muted ? 0.35 : 1
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !capturing || reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(Self.layers.indices, id: \.self) { index in
                    let layer = Self.layers[index]
                    LiveVoiceWaveLine(
                        cycles: layer.cycles,
                        phase: time * layer.speed,
                        amplitude: amplitude * layer.height
                    )
                    .stroke(.white.opacity(layer.opacity), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
            }
        }
        .opacity(visibility)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: amplitude)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LiveVoiceWaveLine: Shape {
    var cycles: Double
    var phase: Double
    var amplitude: Double

    var animatableData: Double {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = max(Int(rect.width / 2), 1)
        for step in 0...steps {
            let position = Double(step) / Double(steps)
            // Pinned at both ends so the line tapers instead of being cut off.
            let envelope = sin(.pi * position)
            let wave = sin(position * cycles * 2 * .pi + phase)
            let point = CGPoint(
                x: rect.minX + rect.width * position,
                y: rect.midY + rect.height / 2 * amplitude * envelope * wave
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }
}
