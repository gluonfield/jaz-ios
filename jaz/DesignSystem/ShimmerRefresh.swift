import SwiftUI

extension View {
    /// Pull-to-refresh with the same status text as other loading surfaces.
    func shimmerRefreshable(action: @escaping @MainActor () async -> Void) -> some View {
        modifier(ShimmerRefreshModifier(action: action))
    }
}

private struct ShimmerRefreshModifier: ViewModifier {
    let action: @MainActor () async -> Void

    @State private var ready = false
    @State private var refreshing = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top < -72
            } action: { _, pulled in
                if !refreshing {
                    ready = pulled
                }
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                if oldPhase == .interacting && newPhase != .interacting && ready && !refreshing {
                    ready = false
                    refreshing = true
                }
            }
            .overlay(alignment: .top) {
                if refreshing || ready {
                    Text(refreshing ? "Refreshing…" : "Release to refresh")
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .liveShimmer(active: refreshing)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(JazTheme.bg, in: Capsule())
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAction(named: Text("Refresh")) {
                if !refreshing {
                    refreshing = true
                }
            }
            .task(id: refreshing) {
                guard refreshing else { return }
                await action()
                refreshing = false
            }
    }
}
