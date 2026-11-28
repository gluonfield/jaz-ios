import SwiftUI
import UIKit

private let transcriptNearBottomThreshold: CGFloat = 80
private let transcriptBottomEdgeTolerance: CGFloat = 2
/// Larger than any composer resize; only the keyboard grows the viewport this much.
private let keyboardSizedGrowth: CGFloat = 150
/// The iOS 26 keyboard's motion as measured frame by frame in the simulator:
/// critically damped with a 0.28 s response.
private let keyboardMotion = Animation.spring(response: 0.28, dampingFraction: 1)
/// How content added at the pinned bottom edge settles into place.
private let settleDuration: TimeInterval = 0.32
private let settleBounce: CGFloat = 0.14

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

    /// Resumes following the latest message and scrolls the transcript to
    /// its bottom edge.
    @MainActor
    mutating func scrollToBottom(
        position: inout ScrollPosition,
        reduceMotion: Bool,
        animation: Animation = .easeOut(duration: 0.22)
    ) {
        resumeFollowing()
        if !reduceMotion {
            withAnimation(animation) {
                position.scrollTo(edge: .bottom)
            }
        } else {
            position.scrollTo(edge: .bottom)
        }
    }
}

/// The scroll metrics that decide how the transcript reacts to its viewport
/// changing height (keyboard, composer growth, find bar).
struct TranscriptViewport: Equatable {
    static let nearBottomThreshold: CGFloat = transcriptNearBottomThreshold

    /// Visible height of the scroll container.
    var height: CGFloat
    /// Bottom edge of the visible region, in content coordinates.
    var visibleBottom: CGFloat
    var contentHeight: CGFloat
    /// Current offset in `ScrollPosition.scrollTo(y:)` coordinates.
    var offsetY: CGFloat
    /// How far the content reaches past the viewport. Only content taller than
    /// the viewport is pinned to its bottom edge; shorter content sits at the top.
    var overflow: CGFloat

    init(
        height: CGFloat,
        visibleBottom: CGFloat,
        contentHeight: CGFloat,
        offsetY: CGFloat = 0,
        overflow: CGFloat = 0
    ) {
        self.height = height
        self.visibleBottom = visibleBottom
        self.contentHeight = contentHeight
        self.offsetY = offsetY
        self.overflow = overflow
    }

    init(_ geometry: ScrollGeometry) {
        height = geometry.containerSize.height
        visibleBottom = geometry.visibleRect.maxY
        contentHeight = geometry.contentSize.height
        offsetY = geometry.contentOffset.y + geometry.contentInsets.top
        overflow = max(
            0,
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom -
                geometry.containerSize.height
        )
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

    /// How far the native bottom anchor just moved content that grew at the
    /// bottom edge (a sent message or a new activity row), when that shift is
    /// small enough to show as motion rather than a jump. Shrinking already
    /// follows the disclosure's animation; a second offset would jump ahead
    /// of it. Content that fits the viewport stays at the top as it grows.
    func pinnedContentShift(after next: TranscriptViewport) -> CGFloat? {
        guard contentHeight > 0,
              abs(next.height - height) <= 0.5,
              isAtBottom,
              next.isAtBottom
        else { return nil }
        let shift = next.overflow - overflow
        guard shift > 0.5, shift <= next.height / 2 else { return nil }
        return shift
    }
}

/// Messages dissolve into the background as they pass up under the title, so
/// the title, the clock and the status icons stay clear of them. It is the
/// background drawn over the top safe area, easing out to nothing where the
/// transcript's own area begins: a fade, never a blur. A mask would also cut
/// off the transcript where it draws on behind the dock.
private struct TranscriptTopFade: View {
    /// How far above the transcript's own area a message is gone: the height
    /// of the title, so the status bar above it stays clean.
    private static let reach: CGFloat = 52

    var body: some View {
        GeometryReader { transcript in
            let height = transcript.safeAreaInsets.top
            LinearGradient(stops: Self.stops(over: height), startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .offset(y: -height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Solid down to the fade, which dims a message quickly as it passes
    /// under the title and settles gently into the background.
    private static func stops(over height: CGFloat) -> [Gradient.Stop] {
        // A safe area shorter than the fade is all fade.
        let start = height > reach ? 1 - reach / height : 0
        let fade = stride(from: 0.0, through: 1.0, by: 0.125).map { fraction in
            Gradient.Stop(color: JazTheme.bg.opacity(1 - fraction * fraction), location: start + fraction * (1 - start))
        }
        return [Gradient.Stop(color: JazTheme.bg, location: 0)] + fade
    }
}

/// The sole SwiftUI owner of transcript scrolling mechanics. The parent owns
/// intent (follow latest versus browse history); this view maps that intent to
/// native anchors, positions the transcript during its first appearance,
/// keeps the bottom edge in place during viewport resizes while browsing,
/// and reports user scrolling.
struct TranscriptScrollContainer<Content: View>: View {
    @Binding private var position: ScrollPosition
    @Binding private var isNearBottom: Bool

    private let sizeChangeAnchor: UnitPoint?
    private let leadingContentID: String?
    private let onUserInteraction: () -> Void
    private let onUserScrollSettled: (Bool) -> Void
    private let onTap: () -> Void
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: ScrollPhase = .idle
    @State private var atBottom = true
    @State private var surface = TranscriptScrollSurface()
    @State private var settledLeadingID: String?

    init(
        position: Binding<ScrollPosition>,
        isNearBottom: Binding<Bool>,
        sizeChangeAnchor: UnitPoint?,
        leadingContentID: String? = nil,
        onUserInteraction: @escaping () -> Void,
        onUserScrollSettled: @escaping (Bool) -> Void = { _ in },
        onTap: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        _position = position
        _isNearBottom = isNearBottom
        self.sizeChangeAnchor = sizeChangeAnchor
        self.leadingContentID = leadingContentID
        self.onUserInteraction = onUserInteraction
        self.onUserScrollSettled = onUserScrollSettled
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        ScrollView {
            content
                .background(TranscriptAppearance(
                    surface: surface,
                    appearing: {
                        if sizeChangeAnchor == .bottom {
                            position.scrollTo(edge: .bottom)
                        }
                    },
                    appeared: {
                        // The navigation transition can reapply an offset from
                        // before the final safe area reached the scroll view.
                        if sizeChangeAnchor == .bottom, phase == .idle {
                            surface.pinToBottom()
                        }
                    }
                ))
        }
        // The transcript scrolls on behind the composer dock below it, so it
        // shows around and through the dock instead of ending at a blank strip.
        .scrollClipDisabled()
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
            // A changed first item means the change is at the top (history
            // window), where the anchor already keeps the view still.
            let changedAtBottom = settledLeadingID == leadingContentID
            settledLeadingID = leadingContentID
            guard phase == .idle else { return }
            if sizeChangeAnchor != nil {
                if changedAtBottom {
                    settle(old.pinnedContentShift(after: new))
                }
                return
            }
            guard let offset = old.offsetKeepingBottomEdge(after: new) else { return }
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
        // Above the transcript, its own fade takes the place of the system's blur.
        .scrollEdgeEffectHidden(true, for: .top)
        .overlay {
            TranscriptTopFade()
        }
    }

    /// The native bottom anchor moves pinned content in one frame. Draw it at
    /// its previous place for that frame, then let it glide into position.
    private func settle(_ shift: CGFloat?) {
        guard let shift, !reduceMotion else { return }
        surface.glide(from: shift)
    }
}

/// Floating down-arrow button shown above the composer when the reader scrolls
/// up past the near-bottom threshold, shared by normal threads and bot chats.
struct TranscriptScrollToBottomButton: View {
    var visible: Bool
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            LucideGlyph(icon: .arrowDown, size: 17)
                .foregroundStyle(JazTheme.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(JazTheme.surface))
                .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        }
        .buttonStyle(PressableButtonStyle())
        .contentShape(Circle())
        .padding(.bottom, 6)
        .opacity(visible ? 1 : 0)
        .scaleEffect(visible || reduceMotion ? 1 : 0.85)
        .offset(y: visible || reduceMotion ? 0 : 6)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0), value: visible)
        .accessibilityHidden(!visible)
        .accessibilityLabel("Scroll to latest message")
    }
}

/// Glides the transcript into place on the render server. A streamed answer
/// grows several times a second; offsetting the content in SwiftUI moved
/// every text view in the transcript on every frame of each glide.
private final class TranscriptScrollSurface {
    /// A view inside the transcript's scroll view.
    fileprivate weak var anchor: UIView?

    private var scrollView: UIScrollView? {
        var ancestor = anchor?.superview
        while let view = ancestor, !(view is UIScrollView) {
            ancestor = view.superview
        }
        return ancestor as? UIScrollView
    }

    func pinToBottom() {
        guard let scrollView else { return }
        let insets = scrollView.adjustedContentInset
        let bottom = max(-insets.top, scrollView.contentSize.height + insets.bottom - scrollView.bounds.height)
        guard abs(scrollView.contentOffset.y - bottom) > transcriptBottomEdgeTolerance else { return }
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: bottom), animated: false)
    }

    /// Draws the content `shift` points lower than it now sits and lets it
    /// rise into place. Glides still under way carry on beneath a new one.
    func glide(from shift: CGFloat) {
        guard let scrollView else { return }
        let glide = CASpringAnimation(perceptualDuration: settleDuration, bounce: settleBounce)
        glide.keyPath = "bounds.origin.y"
        glide.isAdditive = true
        glide.fromValue = -shift
        glide.toValue = 0
        glide.duration = glide.settlingDuration
        scrollView.layer.add(glide, forKey: nil)
    }
}

/// Reports the first presentation and locates the native scroll view.
private struct TranscriptAppearance: UIViewControllerRepresentable {
    let surface: TranscriptScrollSurface
    let appearing: () -> Void
    let appeared: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        surface.anchor = controller.view
        controller.appearing = appearing
        controller.appeared = appeared
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.appearing = appearing
        controller.appeared = appeared
    }

    final class Controller: UIViewController {
        var appearing: () -> Void = {}
        var appeared: () -> Void = {}
        private var hasPresented = false

        // The safe area is available during this callback, before the push
        // displays the transcript at its initial offset.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard !hasPresented else { return }
            appearing()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !hasPresented else { return }
            hasPresented = true
            appeared()
        }
    }
}
