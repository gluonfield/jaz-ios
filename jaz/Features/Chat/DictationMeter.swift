import SwiftUI

/// The microphone supplies levels at irregular intervals. Bars keep their original
/// sample time as they move, independent of how often the display redraws.
nonisolated struct DictationWaveform {
    static let interval = 0.065
    static let pitch = 6.0
    private var samples: [(time: TimeInterval, level: Double)] = []

    mutating func record(_ level: Double, at time: TimeInterval) {
        if let last = samples.last, time < last.time { samples.removeAll() }
        samples.append((time, min(1, max(0, level * 6))))
        if samples.count > 256 { samples.removeFirst() }
    }

    /// Walk the signal once, newest to oldest. Fade bars at both ends instead of popping in and out.
    func bars(at time: TimeInterval, width: Double, draw: (Double, Double, Double) -> Void) {
        let tick = (time / Self.interval).rounded(.down)
        var index = samples.count - 1
        let newest = tick * Self.interval
        // Leave a short window for the next microphone level to arrive.
        var stamp = newest - 0.1
        var x = width - (time - newest) * Self.pitch / Self.interval
        while x > 0 {
            while index >= 0 && samples[index].time > stamp { index -= 1 }
            var amplitude = index < 0 ? 0 : samples[index].level
            if index + 1 < samples.count {
                let next = samples[index + 1]
                let start = max(index < 0 ? next.time - Self.interval : samples[index].time, next.time - 0.1)
                if stamp > start {
                    amplitude += (next.level - amplitude) * (stamp - start) / (next.time - start)
                }
            }
            let fade = min(1, min(x, width - x) / (Self.pitch * 2))
            draw(x, 3 + amplitude * 23, fade)
            stamp -= Self.interval
            x -= Self.pitch
        }
    }
}

struct DictationMeter: View {
    let dictation: ComposerDictation
    @State private var waveform = DictationWaveform()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme

    private var animate: Bool {
        !reduceMotion && scenePhase == .active
    }

    private var accent: Color {
        scheme == .dark ? Color(red: 0.42, green: 0.73, blue: 1) : Color.blue
    }

    var body: some View {
        let level = dictation.level
        HStack(spacing: 8) {
            LiveRecordingDot(color: accent, animate: animate)
            TimelineView(.animation(paused: !animate)) { timeline in
                Canvas { context, size in
                    let time = animate ? timeline.date.timeIntervalSinceReferenceDate : 0
                    let width = max(1, size.width)
                    waveform.bars(at: time, width: size.width) { x, sampleHeight, edgeFade in
                        let position = min(1, max(0, x / width))
                        let normalized = (sampleHeight - 3) / 23
                        let idle = animate
                            ? 0.06 + 0.05 * (0.5 + 0.5 * sin(time * 2.8 - position * 12))
                            : 0.14
                        let strength = animate ? max(normalized, idle) : max(min(1, level * 6), 0.14)
                        let height = 3.5 + strength * 22
                        let rect = CGRect(x: x - 1.5, y: (size.height - height) / 2, width: 3, height: height)
                        let opacity = (0.28 + strength * 0.72) * (0.3 + position * 0.7) * edgeFade
                        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(accent.opacity(opacity)))
                    }
                }
            }
            .frame(height: 32)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.96),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .clipped()
        }
        .padding(.leading, 4)
        .onChange(of: level, initial: true) { _, level in
            waveform.record(level, at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
    }
}

private struct LiveRecordingDot: View {
    let color: Color
    let animate: Bool
    @State private var breathing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .scaleEffect(animate && breathing ? 1.18 : 0.88)
            .opacity(animate && breathing ? 1 : 0.58)
            .accessibilityHidden(true)
            .task(id: animate) {
                guard animate else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        breathing = false
                    }
                    return
                }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    breathing = true
                }
            }
    }
}
