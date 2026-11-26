import SwiftUI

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
            // Persistently track the host window bounds so heroLayerFrame is
            // already populated before the first tap and across rotations.
            Color.clear
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    coordinator.updateHeroLayerFrame(rect)
                }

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

    private var canMorph: Bool {
        coordinator.canMorphActiveTransition(reduceMotion: reduceMotion)
    }

    private var detailsSurfaceOpacity: CGFloat {
        coordinator.phase == .preparing
            ? 0.001
            : BotDetailsHeroMotion.detailsContentOpacity(expansion: expansion)
    }

    private var backdropOpacity: CGFloat {
        coordinator.phase == .preparing
            ? 0
            : BotDetailsHeroMotion.backdropOpacity(expansion: expansion)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            JazTheme.bg
                .ignoresSafeArea()
                .opacity(backdropOpacity)

            BotDetailsView(
                botID: botID,
                focusesName: coordinator.focusesName,
                heroCoordinator: coordinator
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
            .gesture(interactiveDismissGesture(axis: .pullDown, minimumDistance: 8, state: $grabberDragActive))
            .accessibilityHidden(true)
    }

    private var leadingEdgeSwipeStrip: some View {
        Color.clear
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(interactiveDismissGesture(axis: .leadingEdgeSwipe, minimumDistance: 10, state: $edgeDragActive))
            .accessibilityHidden(true)
    }

    private func interactiveDismissGesture(
        axis: BotDetailsHeroDragAxis,
        minimumDistance: CGFloat,
        state: GestureState<Bool>
    ) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .local)
            .updating(state) { _, active, _ in
                active = true
            }
            .onChanged { value in
                if coordinator.activeDragAxis != axis {
                    switch axis {
                    case .leadingEdgeSwipe:
                        guard value.translation.width > 0,
                              value.translation.width > abs(value.translation.height) * 0.85
                        else { return }
                    case .pullDown:
                        guard value.translation.height > 0,
                              value.translation.height > abs(value.translation.width) * 1.15
                        else { return }
                    }
                }
                coordinator.updateInteractiveDismiss(translation: value.translation, axis: axis)
            }
            .onEnded { value in
                coordinator.endInteractiveDismiss(
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation,
                    velocity: value.velocity,
                    axis: axis,
                    reduceMotion: reduceMotion
                )
            }
    }

    private func heroFlightLayer(_ bot: Bot) -> some View {
        let source = coordinator.localSource
        let destination = canMorph ? coordinator.localDestination : source
        let destinationAvatarSize = BotDetailsHeroMotion.destinationAvatarSize(
            editableFace: coordinator.destinationUsesEditableFace
        )
        let activeDestAvatarCenter = BotDetailsHeroMotion.interpolatedCenter(
            from: destination.avatar,
            to: source.avatar,
            progress: coordinator.dragProgress
        )
        let activeDestNameCenter = BotDetailsHeroMotion.interpolatedCenter(
            from: destination.name,
            to: source.name,
            progress: coordinator.dragProgress
        )
        let avatarScale = BotDetailsHeroMotion.interpolatedScale(
            collapsedScale: BotDetailsHeroMotion.avatarCollapsedScale(destinationSize: destinationAvatarSize),
            expansion: expansion
        )
        let nameScale = BotDetailsHeroMotion.interpolatedScale(
            collapsedScale: BotDetailsHeroMotion.nameCollapsedScale,
            expansion: expansion
        )
        let maxNameWidth = BotDetailsHeroMotion.interpolatedNameMaxWidth(
            sourceWidth: source.name.width,
            destinationWidth: destination.name.width,
            containerWidth: coordinator.heroLayerFrame.width,
            expansion: expansion
        )
        let avatarID = BotDetailsHeroElement.avatar(botID)
        let nameID = BotDetailsHeroElement.name(botID)
        let showsHero = coordinator.showsHeroFlightLayer(reduceMotion: reduceMotion)

        return ZStack(alignment: .topLeading) {
            matchedAnchor(id: avatarID, size: source.avatar.size, center: CGPoint(x: source.avatar.midX, y: source.avatar.midY), isSource: !coordinator.isExpanded)
            matchedAnchor(id: avatarID, size: destination.avatar.size, center: activeDestAvatarCenter, isSource: coordinator.isExpanded)
            matchedAnchor(id: nameID, size: source.name.size, center: CGPoint(x: source.name.midX, y: source.name.midY), isSource: !coordinator.isExpanded)
            matchedAnchor(id: nameID, size: destination.name.size, center: activeDestNameCenter, isSource: coordinator.isExpanded)

            heroAvatar(bot, destinationSize: destinationAvatarSize)
                .scaleEffect(avatarScale)
                .matchedGeometryEffect(id: avatarID, in: heroNamespace, properties: .position, isSource: false)
                .opacity(showsHero ? 1 : 0)

            Text(bot.name)
                .font(JazFont.ui(BotDetailsHeroMotion.destinationNameFontSize, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: maxNameWidth)
                .scaleEffect(nameScale)
                .matchedGeometryEffect(id: nameID, in: heroNamespace, properties: .position, isSource: false)
                .opacity(showsHero ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }

    private func matchedAnchor(
        id: BotDetailsHeroElement,
        size: CGSize,
        center: CGPoint,
        isSource: Bool
    ) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .matchedGeometryEffect(id: id, in: heroNamespace, properties: .position, isSource: isSource)
            .position(x: center.x, y: center.y)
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
