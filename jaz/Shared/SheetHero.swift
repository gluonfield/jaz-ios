import SwiftUI
import UIKit

/// The end of a flight a view marks: on the screen that presents the sheet,
/// or in the sheet.
nonisolated enum SheetHeroEnd: Hashable, Sendable {
    case source
    case destination
}

/// Where a flying copy is drawn for how far its sheet has risen.
nonisolated enum SheetHeroMotion {
    struct Pose: Equatable {
        var center: CGPoint
        var scale: CGFloat
        var opacity: CGFloat
    }

    /// How far the sheet has risen: 0 below the screen, 1 where it rests.
    static func progress(sheetTop: CGFloat, restTop: CGFloat, screenBottom: CGFloat) -> CGFloat {
        let travel = screenBottom - restTop
        guard travel > 0 else { return 0 }
        return min(1, max(0, (screenBottom - sheetTop) / travel))
    }

    /// Both copies share a left edge, a middle line and a drawn height, so
    /// what they have in common is drawn in one place as they trade places: a
    /// face over a face, and a name over as much of it as both show. They
    /// trade early, near the screen's place where both are small and any
    /// difference between them is too: the destination's copy fades in over
    /// the first quarter, and the source's is gone beneath it by the half.
    /// They drop before they move across, so views side by side on the screen
    /// and stacked in the sheet pass without crossing.
    static func poses(source: CGRect, destination: CGRect, progress: CGFloat) -> (source: Pose, destination: Pose) {
        let t = min(1, max(0, progress))
        let across = t * t
        let down = 1 - (1 - t) * (1 - t)
        let left = source.minX + (destination.minX - source.minX) * across
        let middle = source.midY + (destination.midY - source.midY) * down
        let height = source.height + (destination.height - source.height) * t
        func pose(of frame: CGRect, opacity: CGFloat) -> Pose {
            let scale = frame.height > 0 ? height / frame.height : 1
            return Pose(center: CGPoint(x: left + frame.width * scale / 2, y: middle), scale: scale, opacity: opacity)
        }
        return (
            pose(of: source, opacity: min(1, max(0, 2 - 4 * t))),
            pose(of: destination, opacity: min(1, 4 * t))
        )
    }
}

/// Flies copies of marked views between a screen and the sheet it presents,
/// in step with the sheet: as it rises they leave their places on the screen
/// for their places in the sheet, and they return as it falls, under a finger
/// or not.
///
/// Every frame of a flight is drawn from where the sheet and the marked views
/// are on screen at that moment, so nothing is measured ahead or remembered.
/// The sheet itself is the system's.
@MainActor
@Observable
final class SheetHero {
    /// Whether copies are flying. The views they are copies of go undrawn
    /// meanwhile, at both ends.
    var isFlying: Bool {
        flight != nil
    }

    private var flight: Flight?
    @ObservationIgnored private var marks: [Mark: Marked] = [:]

    // MARK: Marks

    fileprivate func mark(_ id: String, _ end: SheetHeroEnd, anchor: UIView, copy: AnyView) {
        let mark = Mark(id: id, end: end)
        marks[mark] = Marked(anchor: anchor, copy: copy)
        flight?.copies[mark]?.rootView = copy
    }

    // MARK: The sheet's moves

    /// The sheet starts to rise or fall.
    fileprivate func sheetWillMove(_ probe: SheetHeroProbe) {
        let sheet = probe.sheet
        guard flight == nil, sheet.isBeingPresented || sheet.isBeingDismissed else { return }
        guard !UIAccessibility.isReduceMotionEnabled,
              let window = flightWindow(leavingSheet: sheet.isBeingDismissed)
        else { return }
        flight = Flight(over: window) { [weak self, weak probe] in
            self?.draw(following: probe)
        }
        draw(following: probe)
    }

    /// The sheet came to rest, risen or gone. The views the copies covered
    /// are drawn again on the next pass, so the copies leave after it and
    /// nothing is missing for a frame.
    fileprivate func sheetDidSettle() {
        guard let flight else { return }
        self.flight = nil
        flight.link.isEnabled = false
        DispatchQueue.main.async {
            flight.layer.removeFromSuperview()
        }
    }

    // MARK: Flight

    private func draw(following probe: SheetHeroProbe?) {
        guard let flight, let window = flight.layer.window, let probe else {
            sheetDidSettle()
            return
        }
        let rise = sheetRise(of: probe.sheet, in: window)
        for source in marks.keys where source.end == .source {
            let destination = Mark(id: source.id, end: .destination)
            guard let from = frame(of: source, in: window) else {
                flight.copies[source]?.view.isHidden = true
                flight.copies[destination]?.view.isHidden = true
                continue
            }
            // Until the sheet is drawn, and for a view with no place in it,
            // the copy stays where it left.
            var to = from
            var progress: CGFloat = 0
            if let rise, let place = frame(of: destination, in: window) {
                to = place.offsetBy(dx: 0, dy: -rise.belowRest)
                progress = rise.progress
            }
            let poses = SheetHeroMotion.poses(source: from, destination: to, progress: progress)
            place(source, size: from.size, pose: poses.source)
            place(destination, size: to.size, pose: poses.destination)
        }
    }

    private func place(_ mark: Mark, size: CGSize, pose: SheetHeroMotion.Pose) {
        guard let flight, let marked = marks[mark] else { return }
        let copy = flight.copies[mark] ?? makeCopy(of: marked, for: mark, in: flight)
        guard let view = copy.view else { return }
        view.isHidden = false
        view.bounds.size = size
        view.center = pose.center
        view.transform = CGAffineTransform(scaleX: pose.scale, y: pose.scale)
        view.alpha = pose.opacity
    }

    private func makeCopy(of marked: Marked, for mark: Mark, in flight: Flight) -> UIHostingController<AnyView> {
        let copy = UIHostingController(rootView: marked.copy)
        copy.safeAreaRegions = []
        copy.view.backgroundColor = .clear
        // The destination's copy is drawn over the source's.
        switch mark.end {
        case .source: flight.layer.insertSubview(copy.view, at: 0)
        case .destination: flight.layer.addSubview(copy.view)
        }
        flight.copies[mark] = copy
        return copy
    }

    // MARK: Geometry

    /// The window to fly in, if there is something to fly: marked views on
    /// the screen and, for a sheet about to fall, each one's place in the
    /// sheet in view.
    private func flightWindow(leavingSheet: Bool) -> UIWindow? {
        let sources = marks.filter { $0.key.end == .source && $0.value.anchor?.window != nil }
        guard let window = sources.first?.value.anchor?.window else { return nil }
        guard leavingSheet else { return window }
        let placesInView = sources.keys.allSatisfy { source in
            marks[Mark(id: source.id, end: .destination)]?.anchor.map(Self.isInView) == true
        }
        return placesInView ? window : nil
    }

    /// Where a marked view is drawn in the window this frame, if it is there.
    private func frame(of mark: Mark, in window: UIWindow) -> CGRect? {
        guard let anchor = marks[mark]?.anchor, anchor.window === window else { return nil }
        return Self.frameOnScreen(of: anchor, in: window)
    }

    /// How far the sheet has risen and how far below its rest it is drawn;
    /// nothing until the sheet has been drawn, when it still reads as resting.
    private func sheetRise(of sheet: UIViewController, in window: UIWindow) -> (progress: CGFloat, belowRest: CGFloat)? {
        guard sheet.presentingViewController != nil,
              let presentation = sheet.presentationController,
              let container = presentation.containerView,
              let presented = presentation.presentedView,
              presented.window === window,
              presented.layer.presentation() != nil
        else { return nil }
        let restTop = container.convert(presentation.frameOfPresentedViewInContainerView, to: window).minY
        let top = Self.frameOnScreen(of: presented, in: window).minY
        let progress = SheetHeroMotion.progress(sheetTop: top, restTop: restTop, screenBottom: window.bounds.maxY)
        return (progress, top - restTop)
    }

    /// Where a view is drawn this frame, mid-animation included, at its own
    /// size: the screen behind a sheet is drawn smaller, and a copy is not.
    private static func frameOnScreen(of view: UIView, in window: UIWindow) -> CGRect {
        let layer = view.layer.presentation() ?? view.layer
        let screen = window.layer.presentation() ?? window.layer
        let drawn = layer.convert(layer.bounds, to: screen)
        return CGRect(
            x: drawn.midX - view.bounds.width / 2,
            y: drawn.midY - view.bounds.height / 2,
            width: view.bounds.width,
            height: view.bounds.height
        )
    }

    /// Whether a view is on screen and not scrolled out of its list.
    private static func isInView(_ view: UIView) -> Bool {
        guard view.window != nil else { return false }
        var ancestor = view.superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView {
                let visible = scroll.bounds.inset(by: scroll.adjustedContentInset).insetBy(dx: -1, dy: -1)
                return visible.contains(view.convert(view.bounds, to: scroll))
            }
            ancestor = current.superview
        }
        return true
    }

    private struct Mark: Hashable {
        var id: String
        var end: SheetHeroEnd
    }

    private struct Marked {
        weak var anchor: UIView?
        var copy: AnyView
    }

    /// The copies in the air: a layer over everything in the window, redrawn
    /// as often as the sheet is.
    private final class Flight {
        let layer: UIView
        let link: UIUpdateLink
        var copies: [Mark: UIHostingController<AnyView>] = [:]

        init(over window: UIWindow, eachFrame: @escaping () -> Void) {
            layer = UIView(frame: window.bounds)
            layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            layer.isUserInteractionEnabled = false
            layer.accessibilityElementsHidden = true
            window.addSubview(layer)
            link = UIUpdateLink(view: layer) { _, _ in
                eachFrame()
            }
            link.requiresContinuousUpdates = true
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.isEnabled = true
        }

        /// A flight never outlasts its hero, however the hero goes.
        isolated deinit {
            layer.removeFromSuperview()
        }
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}

extension View {
    /// Marks a view as one end of a flight; the view at the other end carries
    /// the same id. It goes undrawn while its copy flies.
    func sheetHero(_ id: String, _ end: SheetHeroEnd, in hero: SheetHero) -> some View {
        SheetHeroMarked(id: id, end: end, hero: hero, content: self)
    }

    /// Marks the content of the sheet the hero's copies fly to.
    func sheetHeroSheet(_ hero: SheetHero) -> some View {
        background {
            SheetHeroProbeView(hero: hero)
        }
    }
}

private struct SheetHeroMarked<Content: View>: View {
    let id: String
    let end: SheetHeroEnd
    let hero: SheetHero
    let content: Content

    /// A copy is drawn outside the view tree, so it takes along everything
    /// its original is drawn from.
    @Environment(\.self) private var environment

    var body: some View {
        content
            .opacity(hero.isFlying ? 0 : 1)
            .background {
                SheetHeroAnchor(
                    id: id,
                    end: end,
                    hero: hero,
                    copy: AnyView(content.environment(\.self, environment))
                )
            }
    }
}

/// A view that marks where its content is drawn, for the hero to read.
private struct SheetHeroAnchor: UIViewRepresentable {
    let id: String
    let end: SheetHeroEnd
    let hero: SheetHero
    let copy: AnyView

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        hero.mark(id, end, anchor: view, copy: copy)
    }
}

private struct SheetHeroProbeView: UIViewControllerRepresentable {
    let hero: SheetHero

    func makeUIViewController(context: Context) -> SheetHeroProbe {
        SheetHeroProbe()
    }

    func updateUIViewController(_ probe: SheetHeroProbe, context: Context) {
        probe.hero = hero
    }
}

/// Tells the hero when the sheet it sits in starts to move and comes to rest.
private final class SheetHeroProbe: UIViewController {
    weak var hero: SheetHero?

    /// The presented controller this one sits in.
    var sheet: UIViewController {
        var top: UIViewController = self
        while let parent = top.parent {
            top = parent
        }
        return top
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hero?.sheetWillMove(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hero?.sheetDidSettle()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hero?.sheetWillMove(self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hero?.sheetDidSettle()
    }
}
