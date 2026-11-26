import SwiftUI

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
    private(set) var isDestinationHeaderMounted = true
    private(set) var isAtRoot = true

    /// Incremented whenever an animated dismissal returns accessibility focus
    /// to a bot chat header.
    private(set) var focusReturnBotID: String?
    private(set) var focusReturnVersion = 0

    /// Cached global top-bar frames per bot while idle (unobserved so routine
    /// chat layout never invalidates the root shell).
    @ObservationIgnored private var cachedSources: [String: BotDetailsHeroAnchors] = [:]
    @ObservationIgnored private var transitionToken = 0
    @ObservationIgnored private var pendingTransitionTask: Task<Void, Never>?
    @ObservationIgnored private var prepareFallbackTask: Task<Void, Never>?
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

    var localSource: BotDetailsHeroAnchors {
        activeSource.local(in: heroLayerFrame)
    }

    var localDestination: BotDetailsHeroAnchors {
        activeDestination.local(in: heroLayerFrame)
    }

    func canMorphActiveTransition(reduceMotion: Bool) -> Bool {
        BotDetailsHeroMotion.canMorph(
            source: activeSource,
            destination: activeDestination,
            containerFrame: heroLayerFrame,
            reduceMotion: reduceMotion,
            isDestinationMounted: isDestinationHeaderMounted
        )
    }

    /// Single source of truth for hero flight visibility. Both source and
    /// destination real views hide whenever this is true so neither ever
    /// double-draws or flashes empty.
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

    func hidesSourceElements(for botID: String, reduceMotion: Bool) -> Bool {
        presentedBotID == botID && showsHeroFlightLayer(reduceMotion: reduceMotion)
    }

    func hidesDestinationElements(for botID: String, reduceMotion: Bool) -> Bool {
        guard presentedBotID == botID else { return false }
        if phase == .preparing && !reduceMotion {
            return true
        }
        return showsHeroFlightLayer(reduceMotion: reduceMotion)
    }

    func editBadgeOpacity(for botID: String, reduceMotion: Bool) -> CGFloat {
        guard presentedBotID == botID else { return 1 }
        if reduceMotion {
            return isExpanded ? 1 : 0
        }
        return BotDetailsHeroMotion.editBadgeOpacity(expansion: effectiveExpansion)
    }

    // MARK: Geometry & Host State

    func updateSourceFrame(_ rect: CGRect, for botID: String, isAvatar: Bool) {
        guard BotDetailsHeroMotion.isValidRect(rect) else { return }
        var anchors = cachedSources[botID] ?? .empty
        let previous = isAvatar ? anchors.avatar : anchors.name
        guard BotDetailsHeroMotion.rectChangedSignificantly(previous, rect) else { return }
        if isAvatar {
            anchors.avatar = rect
        } else {
            anchors.name = rect
        }
        cachedSources[botID] = anchors
        if presentedBotID == botID && phase != .idle {
            activeSource = anchors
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
        isDestinationHeaderMounted = true
        schedulePreparedOpenIfReady()
    }

    func updateDestinationNameFrame(_ rect: CGRect, for botID: String) {
        guard presentedBotID == botID, BotDetailsHeroMotion.isValidRect(rect) else { return }
        if BotDetailsHeroMotion.rectChangedSignificantly(activeDestination.name, rect) {
            activeDestination.name = rect
        }
        isDestinationHeaderMounted = true
        schedulePreparedOpenIfReady()
    }

    func setDestinationHeaderMounted(_ mounted: Bool, for botID: String) {
        guard presentedBotID == botID, isDestinationHeaderMounted != mounted else { return }
        isDestinationHeaderMounted = mounted
    }

    func updateHeroLayerFrame(_ rect: CGRect) {
        guard BotDetailsHeroMotion.isValidRect(rect) else { return }
        guard BotDetailsHeroMotion.rectChangedSignificantly(heroLayerFrame, rect) else { return }
        heroLayerFrame = rect
        schedulePreparedOpenIfReady()
    }

    func setAtRoot(_ isAtRoot: Bool) {
        if self.isAtRoot != isAtRoot {
            self.isAtRoot = isAtRoot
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

        // Mid-dismiss reversal: keep live geometry and smoothly spring back open.
        if presentedBotID == botID, phase == .closing {
            self.focusesName = focusesName
            activeDragAxis = nil
            dragProgress = 0
            phase = .opening
            let animation = reduceMotion ? BotDetailsHeroMotion.reduceMotionAnimation : BotDetailsHeroMotion.openAnimation
            runExpansionAnimation(animation, expanded: true, token: token) { [weak self] in
                self?.finishOpen(token: token)
            }
            return
        }

        presentedBotID = botID
        self.focusesName = focusesName
        activeSource = cachedSources[botID] ?? .empty
        activeDestination = .empty
        activeDragAxis = nil
        dragProgress = 0
        isDestinationHeaderMounted = true
        isAtRoot = true
        isExpanded = false

        if reduceMotion || !activeSource.isValid {
            phase = .opening
            let animation = reduceMotion ? BotDetailsHeroMotion.reduceMotionAnimation : BotDetailsHeroMotion.openAnimation
            scheduleAfterYield(token: token, expectedPhase: .opening) { [weak self] in
                self?.runExpansionAnimation(animation, expanded: true, token: token) { [weak self] in
                    self?.finishOpen(token: token)
                }
            }
            return
        }

        phase = .preparing
        prepareFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, self.transitionToken == token, self.phase == .preparing else { return }
            self.beginPreparedOpen(token: token)
        }
        schedulePreparedOpenIfReady()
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
            runExpansionAnimation(animation, expanded: false, token: token) { [weak self] in
                self?.finishClose(token: token, closedBotID: closingBotID)
            }
        } else {
            // Yield one turn so the hero layer takes over at full opacity and any
            // optimistic rename re-measures the top bar before reverse flight.
            scheduleAfterYield(token: token, expectedPhase: .closing) { [weak self] in
                guard let self else { return }
                if let closingBotID, let latestSource = self.cachedSources[closingBotID] {
                    self.activeSource = latestSource
                }
                self.runExpansionAnimation(animation, expanded: false, token: token) { [weak self] in
                    self?.finishClose(token: token, closedBotID: closingBotID)
                }
            }
        }
    }

    func dismissImmediately(restoreHeaderFocus: Bool = false) {
        let previousBotID = presentedBotID
        cancelScheduledTasks()
        transitionToken += 1
        resetState()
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
        } else if activeDragAxis != axis {
            return
        }
        // Interrupt any in-flight cancel-drag settle smoothly.
        transitionToken += 1
        dragProgress = BotDetailsHeroMotion.dragProgress(
            translation: translation,
            axis: axis,
            containerSize: activeContainerSize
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
        let size = activeContainerSize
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

    private var activeContainerSize: CGSize {
        heroLayerFrame.size.width > 1 ? heroLayerFrame.size : CGSize(width: 390, height: 844)
    }

    private func cancelInteractiveDismiss(reduceMotion: Bool) {
        transitionToken += 1
        let token = transitionToken
        let animation = reduceMotion
            ? BotDetailsHeroMotion.reduceMotionAnimation
            : BotDetailsHeroMotion.cancelDragAnimation
        // Keep `activeDragAxis` non-nil while the cancel spring runs so the hero
        // avatar and name glide smoothly back into Bot Details before handoff.
        withAnimation(animation) {
            dragProgress = 0
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.transitionToken == token, self.phase == .open else { return }
                self.activeDragAxis = nil
            }
        }
    }

    private func schedulePreparedOpenIfReady() {
        guard phase == .preparing,
              pendingTransitionTask == nil,
              activeDestination.isValid,
              BotDetailsHeroMotion.isValidRect(heroLayerFrame)
        else { return }

        let token = transitionToken
        scheduleAfterYield(token: token, expectedPhase: .preparing) { [weak self] in
            self?.beginPreparedOpen(token: token)
        }
    }

    private func beginPreparedOpen(token: Int) {
        guard transitionToken == token, phase == .preparing else { return }
        cancelScheduledTasks()
        phase = .opening
        runExpansionAnimation(BotDetailsHeroMotion.openAnimation, expanded: true, token: token) { [weak self] in
            self?.finishOpen(token: token)
        }
    }

    private func scheduleAfterYield(
        token: Int,
        expectedPhase: Phase,
        action: @escaping @MainActor () -> Void
    ) {
        pendingTransitionTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.transitionToken == token, self.phase == expectedPhase else { return }
            self.pendingTransitionTask = nil
            action()
        }
    }

    private func runExpansionAnimation(
        _ animation: Animation,
        expanded: Bool,
        token: Int,
        completion: @escaping @MainActor () -> Void
    ) {
        withAnimation(animation) {
            dragProgress = 0
            isExpanded = expanded
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.transitionToken == token else { return }
                completion()
            }
        }
    }

    private func finishOpen(token: Int) {
        guard transitionToken == token, phase == .opening else { return }
        phase = .open
    }

    private func finishClose(token: Int, closedBotID: String?) {
        guard transitionToken == token, phase == .closing else { return }
        resetState()
        if let closedBotID {
            focusReturnBotID = closedBotID
            focusReturnVersion += 1
        }
    }

    private func resetState() {
        onWillDismiss = nil
        phase = .idle
        presentedBotID = nil
        focusesName = false
        isExpanded = false
        dragProgress = 0
        activeDragAxis = nil
        activeDestination = .empty
        isDestinationHeaderMounted = true
    }

    private func cancelScheduledTasks() {
        prepareFallbackTask?.cancel()
        prepareFallbackTask = nil
        pendingTransitionTask?.cancel()
        pendingTransitionTask = nil
    }
}
