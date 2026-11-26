import SwiftUI

/// Matched-geometry identifiers for the two elements that morph between the
/// bot chat top bar and Bot Details.
nonisolated enum BotDetailsHeroElement: Hashable, Sendable {
    case avatar(String)
    case name(String)
}

/// Interactive dismiss gestures supported when Bot Details is at its root.
nonisolated enum BotDetailsHeroDragAxis: Equatable, Sendable {
    case leadingEdgeSwipe
    case pullDown
}

/// Measured frames for a bot header's avatar and name pair.
nonisolated struct BotDetailsHeroAnchors: Equatable, Sendable {
    var avatar: CGRect = .zero
    var name: CGRect = .zero

    static let empty = BotDetailsHeroAnchors()

    var isValid: Bool {
        BotDetailsHeroMotion.isValidRect(avatar) && BotDetailsHeroMotion.isValidRect(name)
    }

    func local(in containerFrame: CGRect) -> BotDetailsHeroAnchors {
        BotDetailsHeroAnchors(
            avatar: BotDetailsHeroMotion.localRect(from: avatar, in: containerFrame),
            name: BotDetailsHeroMotion.localRect(from: name, in: containerFrame)
        )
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

    /// True only when both destination elements remain mounted and visible below
    /// the top bar, preventing a phantom flight from behind the nav bar or a
    /// recycled List header cell.
    static func isDestinationHeaderVisible(
        _ destination: BotDetailsHeroAnchors,
        source: BotDetailsHeroAnchors,
        in containerFrame: CGRect,
        isMounted: Bool = true
    ) -> Bool {
        guard isMounted, destination.isValid, isValidRect(containerFrame) else { return false }
        let visibleTop = max(containerFrame.minY + 12, source.avatar.maxY - 6)
        return destination.avatar.minY >= visibleTop &&
            destination.name.minY >= visibleTop &&
            destination.avatar.maxY <= containerFrame.maxY &&
            destination.name.maxY <= containerFrame.maxY
    }

    static func canMorph(
        source: BotDetailsHeroAnchors,
        destination: BotDetailsHeroAnchors,
        containerFrame: CGRect,
        reduceMotion: Bool,
        isDestinationMounted: Bool = true
    ) -> Bool {
        guard !reduceMotion else { return false }
        guard source.isValid, isValidRect(containerFrame) else { return false }
        return isDestinationHeaderVisible(
            destination,
            source: source,
            in: containerFrame,
            isMounted: isDestinationMounted
        )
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

    /// Unscaled max-width for the flying hero name so long names stay clipped
    /// inside the top-bar pill at expansion 0 and expand smoothly into the
    /// Bot Details header width at expansion 1.
    static func interpolatedNameMaxWidth(
        sourceWidth: CGFloat,
        destinationWidth: CGFloat,
        containerWidth: CGFloat,
        expansion: CGFloat
    ) -> CGFloat {
        let fallbackExpanded = max(120, containerWidth - 56)
        let expandedWidth = destinationWidth > 24 ? min(fallbackExpanded, destinationWidth - 24) : fallbackExpanded
        let collapsedUnscaled = sourceWidth > 1
            ? min(expandedWidth, (sourceWidth + 2) / nameCollapsedScale)
            : expandedWidth
        let t = clampedUnit(expansion)
        return collapsedUnscaled + (expandedWidth - collapsedUnscaled) * t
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
