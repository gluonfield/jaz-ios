import SwiftUI

private let transcriptNearBottomThreshold: CGFloat = 80
private let transcriptBottomEdgeTolerance: CGFloat = 2
/// Larger than any composer resize; only the keyboard grows the viewport this much.
private let keyboardSizedGrowth: CGFloat = 150
/// The iOS 26 keyboard's motion as measured frame by frame in the simulator:
/// critically damped with a 0.28 s response.
private let keyboardMotion = Animation.spring(response: 0.28, dampingFraction: 1)

/// Owns the one sticky choice behind transcript size-change anchoring.
/// Content updates never resume following; only the reader does, by sending,
/// jumping to the latest message or scrolling back to the bottom edge.
struct TranscriptScrollPolicy {
    private(set) var isFollowing = true

    var sizeChangeAnchor: UnitPoint? {
        isFollowing ? .bottom : nil
    }

    mutating func reset() {
        self = TranscriptScrollPolicy()
    }

    mutating func resumeFollowing() {
        isFollowing = true
    }

    mutating func stopFollowing() {
        isFollowing = false
    }

    mutating func userScrollSettled(atBottom: Bool) {
        if atBottom {
            isFollowing = true
        }
    }
}

/// The scroll metrics that decide how the transcript reacts to its viewport
/// changing height (keyboard, composer growth, find bar).
struct TranscriptViewport: Equatable {
    /// Visible height of the scroll container.
    var height: CGFloat
    /// Bottom edge of the visible region, in content coordinates.
    var visibleBottom: CGFloat
    var contentHeight: CGFloat
    /// Current offset in `ScrollPosition.scrollTo(y:)` coordinates.
    var offsetY: CGFloat

    init(_ geometry: ScrollGeometry) {
        height = geometry.containerSize.height
        visibleBottom = geometry.visibleRect.maxY
        contentHeight = geometry.contentSize.height
        offsetY = geometry.contentOffset.y + geometry.contentInsets.top
    }

    var isNearBottom: Bool {
        visibleBottom >= max(0, contentHeight - transcriptNearBottomThreshold)
    }

    var isAtBottom: Bool {
        visibleBottom >= contentHeight - transcriptBottomEdgeTolerance
    }

    /// The offset that keeps the content at the visible bottom edge in place
    /// after the viewport changed height, as chat transcripts do when the
    /// keyboard or composer moves. SwiftUI's bottom size-change anchor only
    /// holds a viewport pinned to the bottom edge, so a reader scrolled into
    /// history needs this correction.
    func offsetKeepingBottomEdge(after next: TranscriptViewport) -> CGFloat? {
        guard height > 0,
              next.height > 0,
              abs(next.height - height) > 0.5
        else { return nil }
        let drift = visibleBottom - next.visibleBottom
        guard abs(drift) > 0.5 else { return nil }
        return max(0, next.offsetY + drift)
    }
}

/// The sole SwiftUI owner of transcript scrolling mechanics. The parent owns
/// intent (follow latest versus browse history); this view maps that intent to
/// native initial- and size-change anchors, keeps the bottom edge in place when
/// the viewport resizes while browsing, and reports user scrolling.
struct TranscriptScrollContainer<Content: View>: View {
    @Binding private var position: ScrollPosition
    @Binding private var isNearBottom: Bool

    private let sizeChangeAnchor: UnitPoint?
    private let onUserInteraction: () -> Void
    private let onUserScrollSettled: (Bool) -> Void
    private let onTap: () -> Void
    private let content: Content

    @State private var phase: ScrollPhase = .idle
    @State private var atBottom = true

    init(
        position: Binding<ScrollPosition>,
        isNearBottom: Binding<Bool>,
        sizeChangeAnchor: UnitPoint?,
        onUserInteraction: @escaping () -> Void,
        onUserScrollSettled: @escaping (Bool) -> Void = { _ in },
        onTap: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        _position = position
        _isNearBottom = isNearBottom
        self.sizeChangeAnchor = sizeChangeAnchor
        self.onUserInteraction = onUserInteraction
        self.onUserScrollSettled = onUserScrollSettled
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        ScrollView {
            content
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(sizeChangeAnchor, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                onTap()
            }
        )
        .onScrollGeometryChange(for: TranscriptViewport.self) { geometry in
            TranscriptViewport(geometry)
        } action: { old, new in
            isNearBottom = new.isNearBottom
            atBottom = new.isAtBottom
            // A following transcript is pinned by the native bottom anchor.
            guard sizeChangeAnchor == nil,
                  phase == .idle,
                  let offset = old.offsetKeepingBottomEdge(after: new)
            else { return }
            if new.height - old.height >= keyboardSizedGrowth {
                // The viewport grows before the closing keyboard moves, and a
                // tap on this scroll view that closed it cuts short any scroll
                // animation started now. Follow the keyboard down on its own
                // curve from the next run loop.
                DispatchQueue.main.async {
                    withAnimation(keyboardMotion) {
                        position.scrollTo(y: offset)
                    }
                }
            } else {
                // Opening rides the keyboard's own transaction; composer
                // resizes are immediate.
                position.scrollTo(y: offset)
            }
        }
        .onScrollPhaseChange { oldPhase, newPhase in
            phase = newPhase
            // `.tracking` also covers a simple tap. Yield only after content
            // actually begins moving under the user's gesture.
            if newPhase == .interacting {
                onUserInteraction()
            } else if newPhase == .idle, oldPhase == .interacting || oldPhase == .decelerating {
                onUserScrollSettled(atBottom)
            }
        }
        // ChatView reserves the composer below the viewport. Keep the newest
        // message fully visible at the bottom, including when the keyboard opens.
        .jazScrollEdgeFade(top: 104)
    }
}
