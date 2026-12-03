import SwiftUI

/// Desktop's `ReasoningEffortSlider`: the picker's effort levels as stops a thumb
/// snaps between, from faster to smarter.
struct ReasoningEffortSlider: View {
    let options: [ReasoningEffortOption]
    @Binding var selection: String

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressing = false

    private let thumb: CGFloat = 32

    /// Desktop's `pickerEffortOptions`: Max stands in as the top stop for a model without xhigh.
    private var stops: [ReasoningEffortOption] {
        let top = options.contains { $0.value == "xhigh" } ? "xhigh" : "max"
        return ["low", "medium", "high", top, "ultracode"].compactMap { value in
            options.first { $0.value == value } ?? options.first { value == "ultracode" && $0.value == "ultra" }
        }
    }

    private var ultra: Bool {
        selection == "ultra" || selection == "ultracode"
    }

    private var label: String {
        options.first { $0.value == selection }?.label ?? NewChatModelCatalog.reasoningLabel(for: selection)
    }

    private var accent: AnyShapeStyle {
        ultra
            ? AnyShapeStyle(LinearGradient(colors: [JazTheme.rainbow[0], JazTheme.rainbow[2], JazTheme.rainbow[4]], startPoint: .leading, endPoint: .trailing))
            : AnyShapeStyle(JazTheme.primary)
    }

    var body: some View {
        let stops = stops
        if stops.count > 1 {
            let index = stops.firstIndex { $0.value == selection }
            layout {
                track(stops, index: index)
                HStack {
                    Text("Faster")
                    Spacer()
                    Text("Smarter")
                }
                .font(.caption)
                .foregroundStyle(JazTheme.ink3)
            }
            .accessibilityAdjustableAction { direction in
                select((index ?? 0) + (direction == .increment ? 1 : -1), of: stops)
            }
        } else {
            layout {
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(JazTheme.ink.opacity(0.05))
                    .frame(height: 28)
                    .frame(height: 44)
            }
        }
    }

    private func layout(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Effort \(Text(label).fontWeight(.semibold).foregroundStyle(accent))")
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink3)
            content()
        }
        .compositingGroup()
        .opacity(isEnabled ? 1 : 0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reasoning effort")
        .accessibilityValue(label)
    }

    private func track(_ stops: [ReasoningEffortOption], index: Int?) -> some View {
        GeometryReader { proxy in
            let mid = proxy.size.height / 2
            let span = (proxy.size.width - thumb) / CGFloat(stops.count - 1)
            let center = { (stop: Int) in thumb / 2 + CGFloat(stop) * span }
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    JazTheme.ink.opacity(0.1)
                    Rectangle()
                        .fill(accent)
                        .frame(width: index.map(center) ?? 0)
                }
                .frame(height: 28)
                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                ForEach(stops.indices, id: \.self) { stop in
                    Circle()
                        .fill(stop < (index ?? -1) && !ultra ? JazTheme.onPrimary.opacity(0.5) : JazTheme.ink.opacity(0.3))
                        .frame(width: 4, height: 4)
                        .position(x: center(stop), y: mid)
                }
                if let index {
                    Circle()
                        .fill(ultra ? JazTheme.primary : .white)
                        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                        .shadow(color: ultra ? JazTheme.primary : .clear, radius: 6)
                        .frame(width: thumb, height: thumb)
                        .scaleEffect(pressing && !reduceMotion ? 1.05 : 1)
                        .animation(.easeOut(duration: 0.15), value: pressing)
                        .position(x: center(index), y: mid)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, pressing, _ in
                        pressing = true
                    }
                    .onChanged { drag in
                        select(Int(((drag.location.x - thumb / 2) / span).rounded()), of: stops)
                    }
            )
        }
        .frame(height: 44)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: index)
        .sensoryFeedback(.selection, trigger: index) { _, _ in
            pressing
        }
    }

    private func select(_ stop: Int, of stops: [ReasoningEffortOption]) {
        let value = stops[min(max(stop, 0), stops.count - 1)].value
        guard isEnabled, value != selection else { return }
        selection = value
    }
}
