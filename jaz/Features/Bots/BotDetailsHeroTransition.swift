import SwiftUI
import UIKit

/// Unique matched-geometry identifiers for the two hero elements that morph
/// between the bot chat top bar and Bot Details.
nonisolated enum BotDetailsHeroElement: Hashable, Sendable {
    case avatar(String)
    case name(String)
}

/// Interactive gestures that smoothly reverse the hero transition back to the
/// chat top bar when Bot Details is at its root.
nonisolated enum BotDetailsHeroDragAxis: Equatable, Sendable {
    case leadingEdgeSwipe
    case pullDown
}

/// Measured global frames for the avatar and name pair of a bot header.
nonisolated struct BotDetailsHeroAnchors: Equatable, Sendable {
    var avatar: CGRect = .zero
    var name: CGRect = .zero

    static let empty = BotDetailsHeroAnchors()

    var isValid: Bool {
        BotDetailsHeroMotion.isValidRect(avatar) && BotDetailsHeroMotion.isValidRect(name)
    }
}

/// Pure geometry, scaling, opacity, and interactive-gesture calculations for the
/// element-level matched-geometry transition between BotChatView and BotDetailsView.
nonisolated enum BotDetailsHeroMotion {
    static let sourceAvatarSize: CGFloat = 22
    static let destinationEditableFaceSize: CGFloat = 64
    static let destinationStaticIconSize: CGFloat = 72
    static let sourceNameFontSize: CGFloat = 15
    static let destinationNameFontSize: CGFloat = 22

    static let leadingEdgeTriggerWidth: CGFloat = 44
    static let dismissProgressThreshold: CGFloat = 0.30
    static let predictedDismissProgressThreshold: CGFloat = 0.45
    static let dismissVelocityThreshold: CGFloat = 650
    static let maxSettleVelocity: Double = 8.0

    static let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let closeAnimation = Animation.spring(response: 0.36, dampingFraction: 0.88)
    static let cancelDragAnimation = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let reduceMotionAnimation = Animation.easeOut(duration: 0.18)

    static var nameCollapsedScale: CGFloat {
        sourceNameFontSize / destinationNameFontSize
    }

    static func destinationAvatarSize(editableFace: Bool) -> CGFloat {
        editableFace ? destinationEditableFaceSize : destinationStaticIconSize
    }

    static func avatarCollapsedScale(destinationSize: CGFloat) -> CGFloat {
        guard destinationSize > 0 else { return 1 }
        return sourceAvatarSize / destinationSize
    }

    static func isValidRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width > 1 && rect.height > 1
    }

    static func localRect(from globalRect: CGRect, in containerFrame: CGRect) -> CGRect {
        CGRect(
            x: globalRect.minX - containerFrame.minX,
            y: globalRect.minY - containerFrame.minY,
            width: globalRect.width,
            height: globalRect.height
        )
    }

    static func rectChangedSignificantly(_ old: CGRect, _ new: CGRect, tolerance: CGFloat = 0.25) -> Bool {
        abs(old.minX - new.minX) > tolerance ||
            abs(old.minY - new.minY) > tolerance ||
            abs(old.width - new.width) > tolerance ||
            abs(old.height - new.height) > tolerance
    }

    static func isDestinationHeaderVisible(
        _ destination: BotDetailsHeroAnchors,
        in containerFrame: CGRect
    ) -> Bool {
        guard destination.isValid, isValidRect(containerFrame) else { return false }
        return destination.avatar.maxY > containerFrame.minY + 12 &&
            destination.name.maxY > containerFrame.minY + 12 &&
            destination.avatar.minY < containerFrame.maxY &&
            destination.name.minY < containerFrame.maxY
    }

    static func canMorph(
        source: BotDetailsHeroAnchors,
        destination: BotDetailsHeroAnchors,
        containerFrame: CGRect,
        reduceMotion: Bool
    ) -> Bool {
        guard !reduceMotion else { return false }
        guard source.isValid, isValidRect(containerFrame) else { return false }
        return isDestinationHeaderVisible(destination, in: containerFrame)
    }

    static func interpolatedCenter(from start: CGRect, to end: CGRect, progress: CGFloat) -> CGPoint {
        let t = clampedUnit(progress)
        return CGPoint(
            x: start.midX + (end.midX - start.midX) * t,
            y: start.midY + (end.midY - start.midY) * t
        )
    }

    static func interpolatedScale(collapsedScale: CGFloat, expansion: CGFloat) -> CGFloat {
        let t = clampedUnit(expansion)
        return collapsedScale + (1 - collapsedScale) * t
    }

    static func backdropOpacity(expansion: CGFloat) -> CGFloat {
        clampedUnit(expansion)
    }

    static func detailsContentOpacity(expansion: CGFloat) -> CGFloat {
        clampedUnit((expansion - 0.14) / 0.86)
    }

    static func editBadgeOpacity(expansion: CGFloat) -> CGFloat {
        clampedUnit((expansion - 0.72) / 0.28)
    }

    static func dragTravel(for axis: BotDetailsHeroDragAxis, containerSize: CGSize) -> CGFloat {
        switch axis {
        case .leadingEdgeSwipe:
            max(180, containerSize.width * 0.55)
        case .pullDown:
            max(180, containerSize.height * 0.36)
        }
    }

    static func dragProgress(
        translation: CGSize,
        axis: BotDetailsHeroDragAxis,
        containerSize: CGSize
    ) -> CGFloat {
        let distance = directionalDistance(translation, axis: axis)
        let travel = dragTravel(for: axis, containerSize: containerSize)
        return clampedUnit(distance / travel)
    }

    static func shouldDismiss(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        velocity: CGSize,
        axis: BotDetailsHeroDragAxis,
        containerSize: CGSize
    ) -> Bool {
        let current = dragProgress(translation: translation, axis: axis, containerSize: containerSize)
        let predicted = dragProgress(translation: predictedEndTranslation, axis: axis, containerSize: containerSize)
        let directionalSpeed = directionalDistance(velocity, axis: axis)
        return current >= dismissProgressThreshold ||
            predicted >= predictedDismissProgressThreshold ||
            directionalSpeed >= dismissVelocityThreshold
    }

    static func settleInitialVelocity(
        velocity: CGSize,
        currentProgress: CGFloat,
        axis: BotDetailsHeroDragAxis,
        containerSize: CGSize
    ) -> Double {
        let remaining = 1 - clampedUnit(currentProgress)
        guard remaining > 0.02 else { return 0 }
        let directionalSpeed = directionalDistance(velocity, axis: axis)
        let travel = dragTravel(for: axis, containerSize: containerSize)
        let normalized = Double(directionalSpeed / travel / remaining)
        return min(maxSettleVelocity, max(0, normalized))
    }

    static func dismissAnimation(initialVelocity: Double, reduceMotion: Bool) -> Animation {
        if reduceMotion {
            return reduceMotionAnimation
        }
        if initialVelocity > 0.05 {
            return .interpolatingSpring(duration: 0.34, bounce: 0, initialVelocity: initialVelocity)
        }
        return closeAnimation
    }

    private static func directionalDistance(_ delta: CGSize, axis: BotDetailsHeroDragAxis) -> CGFloat {
        switch axis {
        case .leadingEdgeSwipe:
            delta.width
        case .pullDown:
            delta.height
        }
    }

    private static func clampedUnit(_ value: CGFloat) -> CGFloat {
        min(1, max(0, value))
    }
}

/// Coordinates element-level matched geometry between a BotChatView top bar and
/// an in-place BotDetailsView overlay hosted above the navigation chrome.
@MainActor
@Observable
final class BotDetailsHeroCoordinator {
    enum Phase: Equatable {
        case idle
        case preparing
        case opening
        case open
        case closing
    }

    private(set) var phase: Phase = .idle
    private(set) var presentedBotID: String?
    private(set) var focusesName = false
    private(set) var isExpanded = false
    private(set) var dragProgress: CGFloat = 0
    private(set) var activeDragAxis: BotDetailsHeroDragAxis?

    private(set) var activeSource = BotDetailsHeroAnchors.empty
    private(set) var activeDestination = BotDetailsHeroAnchors.empty
    private(set) var heroLayerFrame: CGRect = .zero
    private(set) var destinationUsesEditableFace = true
    private(set) var isAtRoot = true
    private(set) var isScrolledToTop = true

    /// Incremented whenever a dismissal returns focus to a specific bot chat header.
    private(set) var focusReturnBotID: String?
    private(set) var focusReturnVersion = 0

    /// Cached global top-bar frames per bot while idle (unobserved to avoid
    /// shell invalidations during ordinary chat scrolling).
    @ObservationIgnored private var cachedSources: [String: BotDetailsHeroAnchors] = [:]
    @ObservationIgnored private var transitionToken = 0
    @ObservationIgnored private var prepareFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledOpenTask: Task<Void, Never>?
    @ObservationIgnored private var activeReduceMotion = false
    @ObservationIgnored var onWillDismiss: (() -> Void)?

    var isPresented: Bool {
        phase != .idle && presentedBotID != nil
    }

    var isInteractiveDismissing: Bool {
        activeDragAxis != nil
    }

    var canStartInteractiveDismiss: Bool {
        phase == .open && isAtRoot
    }

    var effectiveExpansion: CGFloat {
        guard isExpanded else { return 0 }
        return max(0, min(1, 1 - dragProgress))
    }

    var localSourceAvatarRect: CGRect {
        BotDetailsHeroMotion.localRect(from: activeSource.avatar, in: heroLayerFrame)
    }

    var localSourceNameRect: CGRect {
        BotDetailsHeroMotion.localRect(from: activeSource.name, in: heroLayerFrame)
    }

    var localDestinationAvatarRect: CGRect {
        BotDetailsHeroMotion.localRect(from: activeDestination.avatar, in: heroLayerFrame)
    }

    var localDestinationNameRect: CGRect {
        BotDetailsHeroMotion.localRect(from: activeDestination.name, in: heroLayerFrame)
    }

    /// Whether the hero flight layer has valid geometry to morph both elements.
    func canMorphActiveTransition(reduceMotion: Bool) -> Bool {
        BotDetailsHeroMotion.canMorph(
            source: activeSource,
            destination: activeDestination,
            containerFrame: heroLayerFrame,
            reduceMotion: reduceMotion
        )
    }

    /// True while the hero flight layer should visibly render the morphing avatar & name.
    func showsHeroFlightLayer(reduceMotion: Bool) -> Bool {
        guard !reduceMotion, presentedBotID != nil else { return false }
        switch phase {
        case .idle:
            return false
        case .preparing:
            return activeSource.isValid && BotDetailsHeroMotion.isValidRect(heroLayerFrame)
        case .opening, .closing:
            return canMorphActiveTransition(reduceMotion: reduceMotion)
        case .open:
            return isInteractiveDismissing && canMorphActiveTransition(reduceMotion: reduceMotion)
        }
    }

    /// True when the BotChatView top bar should hide its icon & name so the hero
    /// flight layer (or settled details surface) does not double-draw them.
    func hidesSourceElements(for botID: String, reduceMotion: Bool) -> Bool {
        guard presentedBotID == botID else { return false }
        switch phase {
        case .idle:
            return false
        case .preparing:
            return !reduceMotion && activeSource.isValid
        case .opening, .open:
            return !reduceMotion || isExpanded
        case .closing:
            return showsHeroFlightLayer(reduceMotion: reduceMotion)
        }
    }

    /// True when BotDetailsView should hide its real avatar & name in favor of the
    /// flying hero layer.
    func hidesDestinationElements(for botID: String, reduceMotion: Bool) -> Bool {
        guard presentedBotID == botID else { return false }
        switch phase {
        case .idle:
            return false
        case .preparing, .opening:
            return !reduceMotion
        case .open:
            return isInteractiveDismissing && canMorphActiveTransition(reduceMotion: reduceMotion)
        case .closing:
            return canMorphActiveTransition(reduceMotion: reduceMotion)
        }
    }

    func editBadgeOpacity(for botID: String, reduceMotion: Bool) -> CGFloat {
        guard presentedBotID == botID else { return 1 }
        if reduceMotion {
            return isExpanded ? 1 : 0
        }
        return BotDetailsHeroMotion.editBadgeOpacity(expansion: effectiveExpansion)
    }

    // MARK: Geometry Updates

    func updateSourceAvatarFrame(_ rect: CGRect, for botID: String) {
        guard BotDetailsHeroMotion.isValidRect(rect) else { return }
        var anchors = cachedSources[botID] ?? .empty
        guard BotDetailsHeroMotion.rectChangedSignificantly(anchors.avatar, rect) else { return }
        anchors.avatar = rect
        cachedSources[botID] = anchors
        if presentedBotID == botID && phase != .idle {
            activeSource.avatar = rect
        }
    }

    func updateSourceNameFrame(_ rect: CGRect, for botID: String) {
        guard BotDetailsHeroMotion.isValidRect(rect) else { return }
        var anchors = cachedSources[botID] ?? .empty
        guard BotDetailsHeroMotion.rectChangedSignificantly(anchors.name, rect) else { return }
        anchors.name = rect
        cachedSources[botID] = anchors
        if presentedBotID == botID && phase != .idle {
            activeSource.name = rect
        }
    }

    func updateDestinationAvatarFrame(_ rect: CGRect, for botID: String, editableFace: Bool) {
        guard presentedBotID == botID, BotDetailsHeroMotion.isValidRect(rect) else { return }
        if destinationUsesEditableFace != editableFace {
            destinationUsesEditableFace = editableFace
        }
        if BotDetailsHeroMotion.rectChangedSignificantly(activeDestination.avatar, rect) {
            activeDestination.avatar = rect
        }
        scheduleOpenIfPrepared()
    }

    func updateDestinationNameFrame(_ rect: CGRect, for botID: String) {
        guard presentedBotID == botID, BotDetailsHeroMotion.isValidRect(rect) else { return }
        if BotDetailsHeroMotion.rectChangedSignificantly(activeDestination.name, rect) {
            activeDestination.name = rect
        }
        scheduleOpenIfPrepared()
    }

    func updateHeroLayerFrame(_ rect: CGRect) {
        guard BotDetailsHeroMotion.isValidRect(rect) else { return }
        guard BotDetailsHeroMotion.rectChangedSignificantly(heroLayerFrame, rect) else { return }
        heroLayerFrame = rect
        scheduleOpenIfPrepared()
    }

    func updateInteractiveState(isAtRoot: Bool, isScrolledToTop: Bool) {
        if self.isAtRoot != isAtRoot {
            self.isAtRoot = isAtRoot
        }
        if self.isScrolledToTop != isScrolledToTop {
            self.isScrolledToTop = isScrolledToTop
        }
    }

    // MARK: Lifecycle

    func present(botID: String, focusesName: Bool = false, reduceMotion: Bool) {
        if presentedBotID == botID, phase == .preparing || phase == .opening || phase == .open {
            if focusesName {
                self.focusesName = true
            }
            return
        }

        cancelScheduledTasks()
        transitionToken += 1
        let token = transitionToken
        activeReduceMotion = reduceMotion

        // Mid-dismiss reversal: keep current geometry and smoothly spring open.
        if presentedBotID == botID, phase == .closing {
            self.focusesName = focusesName
            activeDragAxis = nil
            dragProgress = 0
            phase = .opening
            let animation = reduceMotion ? BotDetailsHeroMotion.reduceMotionAnimation : BotDetailsHeroMotion.openAnimation
            withAnimation(animation) {
                isExpanded = true
            } completion: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.finishOpen(token: token)
                }
            }
            return
        }

        presentedBotID = botID
        self.focusesName = focusesName
        activeSource = cachedSources[botID] ?? .empty
        activeDestination = .empty
        activeDragAxis = nil
        dragProgress = 0
        isAtRoot = true
        isScrolledToTop = true

        if reduceMotion || !activeSource.isValid {
            isExpanded = false
            phase = .opening
            scheduledOpenTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.transitionToken == token, self.phase == .opening else { return }
                let animation = reduceMotion
                    ? BotDetailsHeroMotion.reduceMotionAnimation
                    : BotDetailsHeroMotion.openAnimation
                withAnimation(animation) {
                    self.isExpanded = true
                } completion: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.finishOpen(token: token)
                    }
                }
            }
            return
        }

        isExpanded = false
        phase = .preparing
        // Safety fallback so presentation never stalls if destination measurement
        // does not fire (for example when a bot was just deleted).
        prepareFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, self.transitionToken == token, self.phase == .preparing else { return }
            self.beginPreparedOpen(token: token)
        }
        scheduleOpenIfPrepared()
    }

    func dismiss(reduceMotion: Bool, initialVelocity: Double = 0) {
        guard phase != .idle else { return }
        if phase == .closing && !isInteractiveDismissing {
            return
        }

        let wasDragging = isInteractiveDismissing
        let closingBotID = presentedBotID
        cancelScheduledTasks()
        if !wasDragging {
            onWillDismiss?()
        }
        transitionToken += 1
        let token = transitionToken
        activeReduceMotion = reduceMotion

        if let closingBotID, let latestSource = cachedSources[closingBotID] {
            activeSource = latestSource
        }

        activeDragAxis = nil
        phase = .closing

        let animation = BotDetailsHeroMotion.dismissAnimation(
            initialVelocity: initialVelocity,
            reduceMotion: reduceMotion
        )

        if wasDragging || reduceMotion {
            runCloseAnimation(animation: animation, token: token, closedBotID: closingBotID)
        } else {
            // Yield one turn so the hero layer takes over at full opacity before the
            // reverse spring starts and any optimistic rename re-measures the top bar.
            scheduledOpenTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.transitionToken == token, self.phase == .closing else { return }
                self.scheduledOpenTask = nil
                if let closingBotID, let latestSource = self.cachedSources[closingBotID] {
                    self.activeSource = latestSource
                }
                self.runCloseAnimation(animation: animation, token: token, closedBotID: closingBotID)
            }
        }
    }

    private func runCloseAnimation(animation: Animation, token: Int, closedBotID: String?) {
        withAnimation(animation) {
            dragProgress = 0
            isExpanded = false
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishClose(token: token, closedBotID: closedBotID)
            }
        }
    }

    func dismissImmediately(restoreHeaderFocus: Bool = false) {
        let previousBotID = presentedBotID
        cancelScheduledTasks()
        transitionToken += 1
        onWillDismiss = nil
        phase = .idle
        presentedBotID = nil
        focusesName = false
        isExpanded = false
        dragProgress = 0
        activeDragAxis = nil
        activeDestination = .empty
        if restoreHeaderFocus, let previousBotID {
            focusReturnBotID = previousBotID
            focusReturnVersion += 1
        }
    }

    // MARK: Interactive Drag Dismiss

    func updateInteractiveDismiss(translation: CGSize, axis: BotDetailsHeroDragAxis) {
        guard phase == .open, isAtRoot else { return }
        if activeDragAxis == nil {
            onWillDismiss?()
            if let botID = presentedBotID, let latestSource = cachedSources[botID] {
                activeSource = latestSource
            }
            activeDragAxis = axis
        }
        guard activeDragAxis == axis else { return }
        let size = heroLayerFrame.size.width > 1 ? heroLayerFrame.size : CGSize(width: 390, height: 844)
        dragProgress = BotDetailsHeroMotion.dragProgress(
            translation: translation,
            axis: axis,
            containerSize: size
        )
    }

    func endInteractiveDismiss(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        velocity: CGSize,
        axis: BotDetailsHeroDragAxis,
        reduceMotion: Bool
    ) {
        guard activeDragAxis == axis, phase == .open else { return }
        let size = heroLayerFrame.size.width > 1 ? heroLayerFrame.size : CGSize(width: 390, height: 844)
        let current = BotDetailsHeroMotion.dragProgress(
            translation: translation,
            axis: axis,
            containerSize: size
        )
        if BotDetailsHeroMotion.shouldDismiss(
            translation: translation,
            predictedEndTranslation: predictedEndTranslation,
            velocity: velocity,
            axis: axis,
            containerSize: size
        ) {
            let initialVelocity = BotDetailsHeroMotion.settleInitialVelocity(
                velocity: velocity,
                currentProgress: current,
                axis: axis,
                containerSize: size
            )
            dismiss(reduceMotion: reduceMotion, initialVelocity: initialVelocity)
        } else {
            cancelInteractiveDismiss(reduceMotion: reduceMotion)
        }
    }

    func cancelInteractiveDismissIfNeeded(reduceMotion: Bool) {
        guard activeDragAxis != nil, phase == .open else { return }
        cancelInteractiveDismiss(reduceMotion: reduceMotion)
    }

    // MARK: Private

    private func cancelInteractiveDismiss(reduceMotion: Bool) {
        let animation = reduceMotion
            ? BotDetailsHeroMotion.reduceMotionAnimation
            : BotDetailsHeroMotion.cancelDragAnimation
        withAnimation(animation) {
            dragProgress = 0
            activeDragAxis = nil
        }
    }

    private func scheduleOpenIfPrepared() {
        guard phase == .preparing,
              scheduledOpenTask == nil,
              activeDestination.isValid,
              BotDetailsHeroMotion.isValidRect(heroLayerFrame)
        else { return }

        let token = transitionToken
        scheduledOpenTask = Task { @MainActor [weak self] in
            // Yield one main-actor turn so SwiftUI commits the source-anchored
            // frame before starting the spring animation to the destination.
            await Task.yield()
            guard let self, self.transitionToken == token, self.phase == .preparing else { return }
            self.beginPreparedOpen(token: token)
        }
    }

    private func beginPreparedOpen(token: Int) {
        guard transitionToken == token, phase == .preparing else { return }
        prepareFallbackTask?.cancel()
        prepareFallbackTask = nil
        scheduledOpenTask = nil
        phase = .opening
        let animation = activeReduceMotion
            ? BotDetailsHeroMotion.reduceMotionAnimation
            : BotDetailsHeroMotion.openAnimation
        withAnimation(animation) {
            isExpanded = true
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishOpen(token: token)
            }
        }
    }

    private func finishOpen(token: Int) {
        guard transitionToken == token, phase == .opening else { return }
        phase = .open
    }

    private func finishClose(token: Int, closedBotID: String?) {
        guard transitionToken == token, phase == .closing else { return }
        onWillDismiss = nil
        phase = .idle
        presentedBotID = nil
        focusesName = false
        isExpanded = false
        dragProgress = 0
        activeDragAxis = nil
        activeDestination = .empty
        if let closedBotID {
            focusReturnBotID = closedBotID
            focusReturnVersion += 1
        }
    }

    private func cancelScheduledTasks() {
        prepareFallbackTask?.cancel()
        prepareFallbackTask = nil
        scheduledOpenTask?.cancel()
        scheduledOpenTask = nil
    }
}

// MARK: - Host Overlay

extension View {
    func botDetailsHeroHost(coordinator: BotDetailsHeroCoordinator) -> some View {
        modifier(BotDetailsHeroHostModifier(coordinator: coordinator))
    }
}

private struct BotDetailsHeroHostModifier: ViewModifier {
    @Bindable var coordinator: BotDetailsHeroCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var heroNamespace

    func body(content: Content) -> some View {
        ZStack {
            content
                .allowsHitTesting(!coordinator.isPresented)
                .accessibilityHidden(coordinator.isPresented)

            if let botID = coordinator.presentedBotID {
                BotDetailsHeroOverlay(
                    botID: botID,
                    coordinator: coordinator,
                    heroNamespace: heroNamespace,
                    reduceMotion: reduceMotion
                )
                .zIndex(10)
            }
        }
    }
}

private struct BotDetailsHeroOverlay: View {
    let botID: String
    @Bindable var coordinator: BotDetailsHeroCoordinator
    let heroNamespace: Namespace.ID
    let reduceMotion: Bool

    @Environment(BotStore.self) private var bots
    @GestureState private var edgeDragActive = false
    @GestureState private var grabberDragActive = false

    private var bot: Bot? {
        bots.bot(botID)
    }

    private var expansion: CGFloat {
        coordinator.effectiveExpansion
    }

    private var showsMorph: Bool {
        coordinator.canMorphActiveTransition(reduceMotion: reduceMotion)
    }

    private var detailsSurfaceOpacity: CGFloat {
        if coordinator.phase == .preparing {
            // Keep layout active on frame 0 so destination rects report immediately.
            return 0.001
        }
        return BotDetailsHeroMotion.detailsContentOpacity(expansion: expansion)
    }

    private var backdropOpacity: CGFloat {
        if coordinator.phase == .preparing {
            return 0
        }
        return BotDetailsHeroMotion.backdropOpacity(expansion: expansion)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    coordinator.updateHeroLayerFrame(rect)
                }

            JazTheme.bg
                .ignoresSafeArea()
                .opacity(backdropOpacity)

            BotDetailsView(
                botID: botID,
                focusesName: coordinator.focusesName,
                heroCoordinator: coordinator,
                onDismiss: {
                    coordinator.dismiss(reduceMotion: reduceMotion)
                },
                onImmediateDismiss: {
                    coordinator.dismissImmediately()
                }
            )
            .opacity(detailsSurfaceOpacity)
            .allowsHitTesting(coordinator.phase == .open && !coordinator.isInteractiveDismissing)
            .overlay(alignment: .top) {
                if coordinator.isAtRoot {
                    pullDownGrabber
                        .opacity(detailsSurfaceOpacity)
                }
            }
            .overlay(alignment: .leading) {
                if coordinator.canStartInteractiveDismiss {
                    leadingEdgeSwipeStrip
                }
            }

            if let bot, coordinator.activeSource.isValid, BotDetailsHeroMotion.isValidRect(coordinator.heroLayerFrame), !reduceMotion {
                heroFlightLayer(bot)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            coordinator.dismiss(reduceMotion: reduceMotion)
        }
        .onChange(of: edgeDragActive) { _, active in
            if !active {
                coordinator.cancelInteractiveDismissIfNeeded(reduceMotion: reduceMotion)
            }
        }
        .onChange(of: grabberDragActive) { _, active in
            if !active {
                coordinator.cancelInteractiveDismissIfNeeded(reduceMotion: reduceMotion)
            }
        }
    }

    private var pullDownGrabber: some View {
        Capsule()
            .fill(JazTheme.ink3.opacity(0.32))
            .frame(width: 36, height: 5)
            .padding(.top, 6)
            .frame(width: 140, height: 34, alignment: .top)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .updating($grabberDragActive) { _, active, _ in
                        active = true
                    }
                    .onChanged { value in
                        guard value.translation.height > 0 else { return }
                        coordinator.updateInteractiveDismiss(translation: value.translation, axis: .pullDown)
                    }
                    .onEnded { value in
                        coordinator.endInteractiveDismiss(
                            translation: value.translation,
                            predictedEndTranslation: value.predictedEndTranslation,
                            velocity: value.velocity,
                            axis: .pullDown,
                            reduceMotion: reduceMotion
                        )
                    }
            )
            .accessibilityHidden(true)
    }

    private var leadingEdgeSwipeStrip: some View {
        Color.clear
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .local)
                    .updating($edgeDragActive) { _, active, _ in
                        active = true
                    }
                    .onChanged { value in
                        guard value.translation.width > 0,
                              coordinator.activeDragAxis == .leadingEdgeSwipe ||
                                value.translation.width > abs(value.translation.height) * 0.85
                        else { return }
                        coordinator.updateInteractiveDismiss(translation: value.translation, axis: .leadingEdgeSwipe)
                    }
                    .onEnded { value in
                        coordinator.endInteractiveDismiss(
                            translation: value.translation,
                            predictedEndTranslation: value.predictedEndTranslation,
                            velocity: value.velocity,
                            axis: .leadingEdgeSwipe,
                            reduceMotion: reduceMotion
                        )
                    }
            )
            .accessibilityHidden(true)
    }

    private func heroFlightLayer(_ bot: Bot) -> some View {
        let localSourceAvatar = coordinator.localSourceAvatarRect
        let localSourceName = coordinator.localSourceNameRect
        let hasValidDestination = showsMorph
        let localDestAvatar = hasValidDestination ? coordinator.localDestinationAvatarRect : localSourceAvatar
        let localDestName = hasValidDestination ? coordinator.localDestinationNameRect : localSourceName

        let destinationAvatarSize = BotDetailsHeroMotion.destinationAvatarSize(
            editableFace: coordinator.destinationUsesEditableFace
        )
        let dragFraction = coordinator.dragProgress
        let activeDestAvatarCenter = BotDetailsHeroMotion.interpolatedCenter(
            from: localDestAvatar,
            to: localSourceAvatar,
            progress: dragFraction
        )
        let activeDestNameCenter = BotDetailsHeroMotion.interpolatedCenter(
            from: localDestName,
            to: localSourceName,
            progress: dragFraction
        )

        let avatarCollapsedScale = BotDetailsHeroMotion.avatarCollapsedScale(destinationSize: destinationAvatarSize)
        let avatarScale = BotDetailsHeroMotion.interpolatedScale(
            collapsedScale: avatarCollapsedScale,
            expansion: expansion
        )
        let nameScale = BotDetailsHeroMotion.interpolatedScale(
            collapsedScale: BotDetailsHeroMotion.nameCollapsedScale,
            expansion: expansion
        )

        let avatarID = BotDetailsHeroElement.avatar(botID)
        let nameID = BotDetailsHeroElement.name(botID)
        let showsHero = coordinator.showsHeroFlightLayer(reduceMotion: reduceMotion)
        let maxNameWidth = max(120, coordinator.heroLayerFrame.width - 56)

        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: localSourceAvatar.width, height: localSourceAvatar.height)
                .matchedGeometryEffect(
                    id: avatarID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: !coordinator.isExpanded
                )
                .position(x: localSourceAvatar.midX, y: localSourceAvatar.midY)

            Color.clear
                .frame(width: localDestAvatar.width, height: localDestAvatar.height)
                .matchedGeometryEffect(
                    id: avatarID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: coordinator.isExpanded
                )
                .position(x: activeDestAvatarCenter.x, y: activeDestAvatarCenter.y)

            Color.clear
                .frame(width: localSourceName.width, height: localSourceName.height)
                .matchedGeometryEffect(
                    id: nameID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: !coordinator.isExpanded
                )
                .position(x: localSourceName.midX, y: localSourceName.midY)

            Color.clear
                .frame(width: localDestName.width, height: localDestName.height)
                .matchedGeometryEffect(
                    id: nameID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: coordinator.isExpanded
                )
                .position(x: activeDestNameCenter.x, y: activeDestNameCenter.y)

            heroAvatar(bot, destinationSize: destinationAvatarSize)
                .scaleEffect(avatarScale)
                .matchedGeometryEffect(
                    id: avatarID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: false
                )
                .opacity(showsHero ? 1 : 0)

            Text(bot.name)
                .font(JazFont.ui(BotDetailsHeroMotion.destinationNameFontSize, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: maxNameWidth)
                .scaleEffect(nameScale)
                .matchedGeometryEffect(
                    id: nameID,
                    in: heroNamespace,
                    properties: .position,
                    isSource: false
                )
                .opacity(showsHero ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func heroAvatar(_ bot: Bot, destinationSize: CGFloat) -> some View {
        if coordinator.destinationUsesEditableFace && !bot.isGroup {
            BotFace(avatar: bot.avatar, size: destinationSize, mood: bot.mood, live: false)
        } else {
            BotIcon(bot: bot, size: destinationSize, live: false)
        }
    }
}
