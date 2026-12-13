import SwiftUI
import UIKit

private let transcriptNearBottomThreshold: CGFloat = 80
private let transcriptBottomEdgeTolerance: CGFloat = 2
/// SwiftUI's bottom size-change anchor follows growth only from the edge
/// itself: a third of a point short of it still follows, two thirds do not.
private let transcriptPinTolerance: CGFloat = 0.5
/// Larger than any composer resize; only the keyboard grows the viewport this much.
private let keyboardSizedGrowth: CGFloat = 150
/// The iOS 26 keyboard's motion as measured frame by frame in the simulator:
/// critically damped with a 0.28 s response.
private let keyboardMotion = Animation.spring(response: 0.28, dampingFraction: 1)
/// How content added at the pinned bottom edge settles into place, and how
/// the status line under a growing reply follows it down. One spring for
/// both: at the bottom edge the two motions cancel and the line holds still.
enum TranscriptSettle {
    static let duration: TimeInterval = 0.32
    static let bounce: CGFloat = 0.14
    static let animation = Animation(StackedSpring(spring: Spring(duration: duration, bounce: bounce)))
}

/// A spring that is added to one still under way, as the transcript's own
/// glides are. SwiftUI's springs instead take over the one under way, which
/// follows another path whenever two overlap.
private struct StackedSpring: CustomAnimation {
    let spring: Spring

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < spring.settlingDuration else { return nil }
        return spring.value(target: value, time: time)
    }
}
/// How the transcript glides back to its latest message.
private let bottomGlide = Animation.easeOut(duration: 0.22)

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// The transcript's content: where a row sits in it changes as content
    /// above the row grows, not as the reader scrolls.
    static var transcriptContent: NamedCoordinateSpace { .named("transcript-content") }
}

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
        animation: Animation = bottomGlide
    ) {
        resumeFollowing()
        position.glideToBottom(reduceMotion: reduceMotion, animation: animation)
    }
}

private extension ScrollPosition {
    /// Scrolls to the bottom edge, gliding there unless motion is reduced.
    @MainActor
    mutating func glideToBottom(reduceMotion: Bool, animation: Animation) {
        withAnimation(reduceMotion ? nil : animation) {
            scrollTo(edge: .bottom)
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
    /// How much of the scroll view the bars above and below it cover.
    var barInsets: CGFloat

    init(
        height: CGFloat,
        visibleBottom: CGFloat,
        contentHeight: CGFloat,
        offsetY: CGFloat = 0,
        overflow: CGFloat = 0,
        barInsets: CGFloat = 0
    ) {
        self.height = height
        self.visibleBottom = visibleBottom
        self.contentHeight = contentHeight
        self.offsetY = offsetY
        self.overflow = overflow
        self.barInsets = barInsets
    }

    init(_ geometry: ScrollGeometry) {
        height = geometry.containerSize.height
        visibleBottom = geometry.visibleRect.maxY
        contentHeight = geometry.contentSize.height
        offsetY = geometry.contentOffset.y + geometry.contentInsets.top
        barInsets = geometry.contentInsets.top + geometry.contentInsets.bottom
        overflow = max(
            0,
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom -
                geometry.containerSize.height
        )
    }

    var isNearBottom: Bool {
        visibleBottom >= max(0, contentHeight - transcriptNearBottomThreshold)
    }

    /// How far the visible bottom sits above the end of the content.
    var bottomGap: CGFloat {
        max(0, contentHeight - visibleBottom)
    }

    var isAtBottom: Bool {
        bottomGap <= transcriptBottomEdgeTolerance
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

/// Keeps a following transcript on its bottom edge. SwiftUI's size-change
/// anchor holds only a transcript that sits exactly on the edge, so one that a
/// change left short of it would stay there and fall further behind with
/// every message. This notices a transcript short of its edge, gives a
/// running animation time to bring it home, and then says whether it must
/// return. An offset carried up off the edge with no finger and no bar
/// arriving is the reader's (VoiceOver bringing a message into view): it
/// rests where it was put.
struct TranscriptBottomHold: Equatable {
    /// How long a transcript may stay short of its edge before it is looked
    /// at: longer than the animations that move it there.
    static let patience: Duration = .milliseconds(250)
    /// A navigation bar's inset and the offset UIKit shifts for it arrive in
    /// neighbouring updates, in either order.
    private static let adjacency: Duration = .milliseconds(50)

    private enum Rest: Equatable {
        /// On its edge, or on its way back to it.
        case bottom
        /// Short of its edge by `gap` and due a look. `carriedAt` is when
        /// the offset moved up off the edge, if that is how it left.
        case strayed(gap: CGFloat, reviewAt: ContinuousClock.Instant, carriedAt: ContinuousClock.Instant?)
        /// Where the reader put it.
        case readers
    }

    private var rest = Rest.bottom
    private var barsMovedAt: ContinuousClock.Instant?

    /// When a transcript seen short of its edge is due a look.
    var reviewAt: ContinuousClock.Instant? {
        guard case .strayed(_, let reviewAt, _) = rest else { return nil }
        return reviewAt
    }

    /// Takes a change seen while the transcript follows and nothing scrolls it.
    mutating func observe(from old: TranscriptViewport, to new: TranscriptViewport, at now: ContinuousClock.Instant) {
        if abs(new.barInsets - old.barInsets) > 0.5 {
            barsMovedAt = now
        }
        let gap = new.bottomGap
        let offsetChange = new.offsetY - old.offsetY
        if rest == .readers, new.isAtBottom {
            rest = .bottom
        }
        switch rest {
        case .bottom:
            guard gap > transcriptPinTolerance else { return }
            let contentStayed = abs(new.contentHeight - old.contentHeight) <= 0.5
            let carriedAt = offsetChange < -0.5 && contentStayed ? now : nil
            rest = .strayed(gap: gap, reviewAt: now + Self.patience, carriedAt: carriedAt)
        case .strayed(_, let reviewAt, let carriedAt):
            guard gap > transcriptPinTolerance else {
                rest = .bottom
                return
            }
            // While something still moves it, the look waits.
            let moving = abs(offsetChange) > 0.5
            rest = .strayed(gap: gap, reviewAt: moving ? now + Self.patience : reviewAt, carriedAt: carriedAt)
        case .readers:
            break
        }
    }

    /// Looks at a transcript still short of its edge, and answers whether
    /// it must return there.
    mutating func mustReturn(at now: ContinuousClock.Instant) -> Bool {
        guard case .strayed(let gap, let reviewAt, let carriedAt) = rest, now >= reviewAt else { return false }
        // UIKit shifts the offset for a bar's inset after SwiftUI anchored
        // it; that move is nobody's choice. Neither is one within the edge's
        // own tolerance.
        let readerCarriedIt = carriedAt.map { carriedAt in
            let barsArrived = barsMovedAt.map { $0 >= carriedAt - Self.adjacency } ?? false
            return gap > transcriptBottomEdgeTolerance && !barsArrived
        } ?? false
        rest = readerCarriedIt ? .readers : .bottom
        return !readerCarriedIt
    }

    /// A scroll, by finger or animation, ended.
    mutating func scrolled(restingAtBottom: Bool) {
        rest = restingAtBottom ? .bottom : .readers
    }

    /// The transcript began or stopped following: nothing is due.
    mutating func followingChanged() {
        if reviewAt != nil {
            rest = .bottom
        }
    }
}

/// The sole SwiftUI owner of transcript scrolling mechanics. The parent owns
/// intent (follow latest versus browse history); this view maps that intent to
/// native anchors, positions the transcript during its first appearance,
/// holds a following transcript on its bottom edge, keeps the bottom edge in
/// place during viewport resizes while browsing, and reports user scrolling.
struct TranscriptScrollContainer<Content: View>: View {
    @Binding private var position: ScrollPosition
    @Binding private var isNearBottom: Bool

    private let sizeChangeAnchor: UnitPoint?
    private let preservesBottomOnResize: Bool
    private let leadingContentID: String?
    private let onUserInteraction: () -> Void
    private let onUserScrollSettled: (Bool) -> Void
    private let onTap: () -> Void
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: ScrollPhase = .idle
    @State private var atBottom = true
    @State private var hold = TranscriptBottomHold()
    @State private var settleGlide = TranscriptSettleGlide()
    @State private var settledLeadingID: String?

    init(
        position: Binding<ScrollPosition>,
        isNearBottom: Binding<Bool>,
        sizeChangeAnchor: UnitPoint?,
        preservesBottomOnResize: Bool = true,
        leadingContentID: String? = nil,
        onUserInteraction: @escaping () -> Void,
        onUserScrollSettled: @escaping (Bool) -> Void = { _ in },
        onTap: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        _position = position
        _isNearBottom = isNearBottom
        self.sizeChangeAnchor = sizeChangeAnchor
        self.preservesBottomOnResize = preservesBottomOnResize
        self.leadingContentID = leadingContentID
        self.onUserInteraction = onUserInteraction
        self.onUserScrollSettled = onUserScrollSettled
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        ScrollView {
            content
                .coordinateSpace(.transcriptContent)
                .background(TranscriptAppearance(glide: settleGlide) {
                    guard sizeChangeAnchor == .bottom, phase == .idle else { return }
                    position.scrollTo(edge: .bottom)
                })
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
            if isNearBottom != new.isNearBottom { isNearBottom = new.isNearBottom }
            if atBottom != new.isAtBottom { atBottom = new.isAtBottom }
            // A changed first item means the change is at the top (history
            // window), where the anchor already keeps the view still.
            let changedAtBottom = settledLeadingID == leadingContentID
            if !changedAtBottom { settledLeadingID = leadingContentID }
            guard phase == .idle else { return }
            if sizeChangeAnchor != nil {
                var nextHold = hold
                nextHold.observe(from: old, to: new, at: .now)
                if nextHold != hold { hold = nextHold }
                if changedAtBottom {
                    settle(old.pinnedContentShift(after: new))
                }
                return
            }
            guard preservesBottomOnResize, let offset = old.offsetKeepingBottomEdge(after: new) else { return }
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
            } else if newPhase == .idle {
                if oldPhase == .interacting || oldPhase == .decelerating {
                    hold.scrolled(restingAtBottom: atBottom)
                    onUserScrollSettled(atBottom)
                }
                if atBottom, preservesBottomOnResize {
                    // Within the edge's tolerance is not on it, and only a
                    // transcript on its edge follows what arrives next.
                    position.scrollTo(edge: .bottom)
                }
            }
        }
        .onChange(of: sizeChangeAnchor == nil) {
            hold.followingChanged()
        }
        // The hold changes only while a transcript is off its edge, so
        // following a pinned one costs the body nothing.
        .task(id: hold.reviewAt) {
            guard let reviewAt = hold.reviewAt else { return }
            try? await Task.sleep(until: reviewAt, clock: .continuous)
            guard !Task.isCancelled, sizeChangeAnchor == .bottom, phase == .idle, hold.mustReturn(at: .now) else { return }
            position.glideToBottom(reduceMotion: reduceMotion, animation: bottomGlide)
        }
        // A fade over the title, never a mask: a mask would also cut off the
        // transcript where it draws on behind the dock.
        .jazTopEdgeFade()
    }

    /// The native bottom anchor moves pinned content in one frame. Draw it at
    /// its previous place for that frame, then let it glide into position.
    private func settle(_ shift: CGFloat?) {
        guard let shift, !reduceMotion else { return }
        settleGlide.start(from: shift)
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
private final class TranscriptSettleGlide {
    /// A view inside the transcript's scroll view.
    fileprivate weak var anchor: UIView?

    /// Draws the content `shift` points lower than it now sits and lets it
    /// rise into place. Glides still under way carry on beneath a new one.
    func start(from shift: CGFloat) {
        guard let scrollView = anchor?.enclosingScrollView else { return }
        let glide = CASpringAnimation(perceptualDuration: TranscriptSettle.duration, bounce: TranscriptSettle.bounce)
        glide.keyPath = "bounds.origin.y"
        glide.isAdditive = true
        glide.fromValue = -shift
        glide.toValue = 0
        glide.duration = glide.settlingDuration
        scrollView.layer.add(glide, forKey: nil)
    }
}

/// Reports the first presentation and configures the native scroll view.
private struct TranscriptAppearance: UIViewControllerRepresentable {
    let glide: TranscriptSettleGlide
    let positionForOpening: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        glide.anchor = controller.view
        controller.positionForOpening = positionForOpening
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.positionForOpening = positionForOpening
        // The viewport can resize without laying out the content's controller.
        controller.disableStatusBarScrollToTop()
    }

    final class Controller: UIViewController {
        var positionForOpening: () -> Void = {}
        private var hasPresented = false

        // The first SwiftUI update can run before the view is attached.
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            disableStatusBarScrollToTop()
        }

        func disableStatusBarScrollToTop() {
            view.enclosingScrollView?.scrollsToTop = false
        }

        // The safe area is available during this callback, before the push
        // displays the transcript at its initial offset.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard !hasPresented else { return }
            positionForOpening()
        }

        // SwiftUI can replay an offset from before the navigation insets
        // arrived. Reassert the bottom after the transition settles.
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !hasPresented else { return }
            hasPresented = true
            positionForOpening()
        }
    }
}

extension UIView {
    /// The nearest scroll view the view sits in.
    var enclosingScrollView: UIScrollView? {
        sequence(first: self, next: \.superview)
            .lazy
            .compactMap { $0 as? UIScrollView }
            .first
    }
}
