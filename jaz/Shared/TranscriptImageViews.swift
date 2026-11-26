import SwiftUI
import UIKit

enum TranscriptImagePhase: Equatable {
    case loading
    case loaded(UIImage)
    case failed
}

/// Loads one transcript image through `TranscriptImageStore` and renders each
/// phase with tap-to-retry support. Cached bitmaps render on the first frame,
/// and SwiftUI re-renders share any in-flight fetch/decode instead of restarting.
struct TranscriptImageLoader<Content: View>: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptImageRefreshGeneration) private var refreshGeneration

    var source: TranscriptImageSource
    var tier: TranscriptImageTier
    var store: TranscriptImageStore
    @ViewBuilder var content: (TranscriptImagePhase, @escaping () -> Void) -> Content

    @State private var phase: TranscriptImagePhase
    @State private var loadedSource: TranscriptImageSource?
    @State private var retryAttempt = 0

    init(
        source: TranscriptImageSource,
        tier: TranscriptImageTier = .thumbnail,
        store: TranscriptImageStore = .shared,
        @ViewBuilder content: @escaping (TranscriptImagePhase, @escaping () -> Void) -> Content
    ) {
        self.source = source
        self.tier = tier
        self.store = store
        self.content = content
        if let cached = store.cachedImage(for: source, tier: tier) {
            _phase = State(initialValue: .loaded(cached))
            _loadedSource = State(initialValue: source)
        } else {
            _phase = State(initialValue: .loading)
            _loadedSource = State(initialValue: nil)
        }
    }

    private struct LoadKey: Hashable {
        var source: TranscriptImageSource
        var tier: TranscriptImageTier
        var baseURL: String
        var mode: ServerMode
        var connected: Bool
        var checking: Bool
        var sessionGeneration: Int
        var retryAttempt: Int
    }

    private var needsConnection: Bool {
        source.requiresConnection(baseURL: connection.baseURL)
    }

    private var loadKey: LoadKey {
        let usesConnection = needsConnection
        return LoadKey(
            source: source,
            tier: tier,
            baseURL: usesConnection ? connection.baseURL : "",
            mode: usesConnection ? connection.mode : .local,
            connected: usesConnection ? (connection.repository != nil) : true,
            checking: usesConnection ? (connection.status == .checking) : false,
            sessionGeneration: source.sessionFileSessionID != nil ? refreshGeneration : 0,
            retryAttempt: retryAttempt
        )
    }

    var body: some View {
        content(phase, retry)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: phase)
            .task(id: loadKey) {
                if let cached = store.cachedImage(for: source, tier: tier) {
                    phase = .loaded(cached)
                    loadedSource = source
                    return
                }
                if loadedSource != source || phase == .failed {
                    phase = .loading
                    loadedSource = nil
                }
                if needsConnection && connection.repository == nil && connection.status == .checking {
                    return
                }
                let image = await store.image(
                    for: source,
                    tier: tier,
                    repository: connection.repository
                )
                guard !Task.isCancelled else {
                    return
                }
                if let image {
                    phase = .loaded(image)
                    loadedSource = source
                } else {
                    phase = .failed
                    loadedSource = nil
                }
            }
    }

    private func retry() {
        store.invalidateCached(source: source)
        loadedSource = nil
        phase = .loading
        retryAttempt += 1
    }
}

/// Subtle, Reduce Motion aware loading shimmer surface for pending inline
/// images and attachment tiles. Pauses automatically when inactive or when
/// Reduce Motion is enabled.
struct ImageLoadingPlaceholderSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        JazTheme.surface
            .overlay {
                if !reduceMotion && scenePhase == .active {
                    ImageSurfaceShimmer(colorScheme: colorScheme)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct ImageSurfaceShimmer: View {
    var colorScheme: ColorScheme

    private var highlight: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.06)
            : Color.white.opacity(0.45)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let cycle: TimeInterval = 1.6
                let progress = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycle) / cycle
                let bandWidth = max(64, size.width * 0.55)
                let travel = size.width + bandWidth * 2
                let centerX = -bandWidth + CGFloat(progress) * travel
                let start = CGPoint(x: centerX - bandWidth / 2, y: size.height * 0.25)
                let end = CGPoint(x: centerX + bandWidth / 2, y: size.height * 0.75)
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: highlight, location: 0.5),
                            .init(color: .clear, location: 1),
                        ]),
                        startPoint: start,
                        endPoint: end
                    )
                )
            }
        }
    }
}

/// A square, cropped attachment tile. The photo fills an overlay so its
/// overflow never widens the tile's layout, hit area or accessibility frame.
struct TranscriptImageTile: View {
    var source: TranscriptImageSource
    var side: CGFloat
    var cornerRadius: CGFloat = JazTheme.radiusControl

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .frame(width: side, height: side)
            .overlay { content }
            .clipShape(shape)
            .overlay(TranscriptImageOutline(cornerRadius: cornerRadius))
            .contentShape(shape)
    }

    private var content: some View {
        TranscriptImageLoader(source: source) { phase, _ in
            switch phase {
            case let .loaded(image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            case .loading:
                ImageLoadingPlaceholderSurface()
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.ink3)
                    }
            case .failed:
                Rectangle()
                    .fill(JazTheme.surface)
                    .overlay {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.jazSystem(18, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
            }
        }
    }
}

/// Hairline outline that keeps light photos separated from the background.
struct TranscriptImageOutline: View {
    var cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder((colorScheme == .dark ? Color.white : Color.black).opacity(0.1), lineWidth: 1)
    }
}
