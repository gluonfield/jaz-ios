import SwiftUI

struct ConnectingPill: View {
    let waiting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        ZStack {
            if visible {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(JazTheme.ink)
                    Text("Connecting")
                        .font(JazFont.ui(12.5, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .glassEffect(.regular.tint(JazTheme.surface2.opacity(0.22)), in: .capsule)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Connecting")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .padding(.top, 41)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: visible)
        .task(id: waiting) {
            guard waiting != visible else { return }
            // Ignore short outages and keep the pill steady across brief
            // successes in the middle of a reconnect.
            try? await Task.sleep(for: .milliseconds(waiting ? 650 : 350))
            guard !Task.isCancelled else { return }
            visible = waiting
        }
    }
}
