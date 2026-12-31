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

    var body: some View {
        let level = dictation.level
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                waveform.bars(at: time, width: size.width) { x, sampleHeight, opacity in
                    let height = reduceMotion ? 3 + min(1, level * 6) * 23 : sampleHeight
                    let rect = CGRect(x: x - 1.5, y: (size.height - height) / 2, width: 3, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(JazTheme.ink2.opacity(opacity)))
                }
            }
        }
        .frame(height: 32)
        .clipped()
        .onChange(of: level, initial: true) { _, level in
            waveform.record(level, at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
    }
}
