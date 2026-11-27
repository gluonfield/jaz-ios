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

    /// Both copies share a centre and a drawn height, so one covers the other
    /// as they trade places: the destination's copy fades in over the first
    /// half, and the source's is gone beneath it by three quarters. They drop
    /// before they move across, so views side by side on the screen and
    /// stacked in the sheet pass without crossing.
    static func poses(source: CGRect, destination: CGRect, progress: CGFloat) -> (source: Pose, destination: Pose) {
        let t = min(1, max(0, progress))
        let across = t * t
        let down = 1 - (1 - t) * (1 - t)
        let center = CGPoint(
            x: source.midX + (destination.midX - source.midX) * across,
            y: source.midY + (destination.midY - source.midY) * down
        )
        let height = source.height + (destination.height - source.height) * t
        return (
            Pose(center: center, scale: scale(height, over: source.height), opacity: min(1, max(0, 3 - 4 * t))),
            Pose(center: center, scale: scale(height, over: destination.height), opacity: min(1, 2 * t))
        )
    }

    private static func scale(_ height: CGFloat, over natural: CGFloat) -> CGFloat {
        natural > 0 ? height / natural : 1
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
    /// Where the marked views are drawn: in their places on the screen, as
    /// copies in flight, or in their places in the sheet.
    enum Phase {
        case docked
        case flying
        case landed
    }

    private(set) var phase: Phase = .docked

    @ObservationIgnored private var marks: [Mark: Marked] = [:]
    @ObservationIgnored private var flight: Flight?

    /// Whether the marked views at an end stay undrawn: both ends while their
    /// copies fly, and the screen's while they sit in the sheet.
    func hides(_ end: SheetHeroEnd) -> Bool {
        switch end {
        case .source: phase != .docked
        case .destination: phase == .flying
        }
    }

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
        guard sheet.isBeingPresented || sheet.isBeingDismissed else { return }
        guard flight == nil else { return }
        guard !UIAccessibility.isReduceMotionEnabled,
              let window = flightWindow(leavingSheet: sheet.isBeingDismissed)
        else {
            phase = .docked
            return
        }
        let layer = UIView(frame: window.bounds)
        layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        layer.isUserInteractionEnabled = false
        layer.accessibilityElementsHidden = true
        window.addSubview(layer)
        let link = UIUpdateLink(view: layer) { [weak self, weak probe] _, _ in
            self?.draw(following: probe)
        }
        link.requiresContinuousUpdates = true
        link.isEnabled = true
        flight = Flight(layer: layer, link: link)
        phase = .flying
        draw(following: probe)
    }

    /// The sheet came to rest, risen or gone.
    fileprivate func sheetDidSettle(risen: Bool) {
        guard phase != .docked else { return }
        endFlight()
        phase = risen ? .landed : .docked
    }

    // MARK: Flight

    private func draw(following probe: SheetHeroProbe?) {
        guard let flight, let window = flight.layer.window, let probe else {
            endFlight()
            phase = .docked
            return
        }
        let sheet = sheetPosition(of: probe.sheet, in: window)
        for source in marks.keys where source.end == .source {
            let destination = Mark(id: source.id, end: .destination)
            guard let sourceAnchor = anchor(source, in: window) else {
                flight.copies[source]?.view.isHidden = true
                flight.copies[destination]?.view.isHidden = true
                continue
            }
            let sourceFrame = Self.frameOnScreen(of: sourceAnchor, in: window)
            guard let sheet, let destinationAnchor = anchor(destination, in: window) else {
                place(source, size: sourceFrame.size, pose: .init(center: sourceFrame.center, scale: 1, opacity: 1))
                flight.copies[destination]?.view.isHidden = true
                continue
            }
            // Where the place in the sheet will be once the sheet rests.
            let destinationFrame = Self.frameOnScreen(of: destinationAnchor, in: window)
                .offsetBy(dx: 0, dy: sheet.restTop - sheet.top)
            let poses = SheetHeroMotion.poses(
                source: sourceFrame,
                destination: destinationFrame,
                progress: SheetHeroMotion.progress(
                    sheetTop: sheet.top,
                    restTop: sheet.restTop,
                    screenBottom: window.bounds.maxY
                )
            )
            place(source, size: sourceFrame.size, pose: poses.source)
            place(destination, size: destinationFrame.size, pose: poses.destination)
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

    /// The views the copies covered are drawn again on the next pass, so the
    /// copies leave after it and nothing is missing for a frame.
    private func endFlight() {
        guard let flight else { return }
        self.flight = nil
        flight.link.isEnabled = false
        let layer = flight.layer
        DispatchQueue.main.async {
            layer.removeFromSuperview()
        }
    }

    // MARK: Geometry

    /// The window to fly in, if there is something to fly: a marked view on
    /// the screen and, for a sheet about to fall, its place in the sheet in
    /// view.
    private func flightWindow(leavingSheet: Bool) -> UIWindow? {
        for (mark, marked) in marks where mark.end == .source {
            guard let window = marked.anchor?.window else { continue }
            guard leavingSheet else { return window }
            if let destination = marks[Mark(id: mark.id, end: .destination)]?.anchor, Self.isInView(destination) {
                return window
            }
        }
        return nil
    }

    private func anchor(_ mark: Mark, in window: UIWindow) -> UIView? {
        guard let anchor = marks[mark]?.anchor, anchor.window === window else { return nil }
        return anchor
    }

    /// The sheet's top edge now and where it rests, in the window; nothing
    /// until the sheet has been drawn, when it still reads as resting.
    private func sheetPosition(of sheet: UIViewController, in window: UIWindow) -> (top: CGFloat, restTop: CGFloat)? {
        guard sheet.presentingViewController != nil,
              let presentation = sheet.presentationController,
              let container = presentation.containerView,
              let presented = presentation.presentedView,
              presented.window === window,
              presented.layer.presentation() != nil
        else { return nil }
        let rest = container.convert(presentation.frameOfPresentedViewInContainerView, to: window)
        return (Self.frameOnScreen(of: presented, in: window).minY, rest.minY)
    }

    /// A view's frame as drawn this frame, mid-animation included.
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

    private final class Flight {
        let layer: UIView
        let link: UIUpdateLink
        var copies: [Mark: UIHostingController<AnyView>] = [:]

        init(layer: UIView, link: UIUpdateLink) {
            self.layer = layer
            self.link = link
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
    /// the same id. It goes undrawn while its copy flies or sits at the other
    /// end.
    func sheetHero(_ id: String, _ end: SheetHeroEnd, in hero: SheetHero?) -> some View {
        SheetHeroMarked(id: id, end: end, hero: hero, content: self)
    }

    /// Marks the content of the sheet the hero's copies fly to.
    func sheetHeroSheet(_ hero: SheetHero?) -> some View {
        background {
            if let hero {
                SheetHeroProbeView(hero: hero)
            }
        }
    }
}

private struct SheetHeroMarked<Content: View>: View {
    let id: String
    let end: SheetHeroEnd
    let hero: SheetHero?
    let content: Content

    @Environment(\.self) private var environment

    var body: some View {
        content
            .opacity(hero?.hides(end) == true ? 0 : 1)
            .background {
                if let hero {
                    SheetHeroAnchor(
                        id: id,
                        end: end,
                        hero: hero,
                        copy: AnyView(content.environment(\.self, environment))
                    )
                }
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
        hero?.sheetDidSettle(risen: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hero?.sheetWillMove(self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hero?.sheetDidSettle(risen: !sheet.isBeingDismissed)
    }
}
