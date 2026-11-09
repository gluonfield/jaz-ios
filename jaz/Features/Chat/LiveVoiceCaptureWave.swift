import SwiftUI

/// Moves while the microphone is open and swells with the user's voice.
/// Lies flat while muted and is hidden when no call is capturing.
struct LiveVoiceCaptureWave: View {
    var level: Double
    var phase: LiveVoiceSession.Phase
    var muted: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var capturing: Bool {
        phase == .listening && !muted
    }

    /// Stays above zero while capturing, so silence still reads as an open microphone.
    private var amplitude: Double {
        capturing ? 0.18 + 0.82 * pow(level, 0.6) : 0
    }

    private var visibility: Double {
        guard phase == .listening else { return 0 }
        return muted ? 0.35 : 1
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !capturing || reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                line(cycles: 2, speed: 3.4, height: 1, opacity: 0.95, time: time)
                line(cycles: 3, speed: -2.6, height: 0.7, opacity: 0.5, time: time)
                line(cycles: 1.4, speed: 2, height: 0.45, opacity: 0.3, time: time)
            }
        }
        .opacity(visibility)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: amplitude)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func line(cycles: Double, speed: Double, height: Double, opacity: Double, time: Double) -> some View {
        LiveVoiceWaveLine(cycles: cycles, phase: time * speed, amplitude: amplitude * height)
            .stroke(.white.opacity(opacity), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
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
