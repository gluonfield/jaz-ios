import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class BotDetailsHeroTransitionTests: XCTestCase {
    private let phoneBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let sampleSource = BotDetailsHeroAnchors(
        avatar: CGRect(x: 144, y: 66, width: 22, height: 22),
        name: CGRect(x: 172, y: 68, width: 68, height: 19)
    )
    private let sampleDestination = BotDetailsHeroAnchors(
        avatar: CGRect(x: 163, y: 122, width: 64, height: 64),
        name: CGRect(x: 28, y: 196, width: 334, height: 44)
    )

    func testHeroScalesAndCoordinateConversionMatchTopBarAndDetailsSizes() {
        XCTAssertEqual(BotDetailsHeroMotion.avatarCollapsedScale(destinationSize: 64), 22.0 / 64.0, accuracy: 0.0001)
        XCTAssertEqual(BotDetailsHeroMotion.avatarCollapsedScale(destinationSize: 72), 22.0 / 72.0, accuracy: 0.0001)
        XCTAssertEqual(BotDetailsHeroMotion.nameCollapsedScale, 15.0 / 22.0, accuracy: 0.0001)

        // Stage Manager / split window with non-zero global origin.
        let container = CGRect(x: 40, y: 24, width: 700, height: 900)
        let global = CGRect(x: 240, y: 90, width: 22, height: 22)
        let local = BotDetailsHeroMotion.localRect(from: global, in: container)
        XCTAssertEqual(local, CGRect(x: 200, y: 66, width: 22, height: 22))

        let mid = BotDetailsHeroMotion.interpolatedCenter(
            from: sampleSource.avatar,
            to: sampleDestination.avatar,
            progress: 0.5
        )
        XCTAssertEqual(mid.x, (sampleSource.avatar.midX + sampleDestination.avatar.midX) / 2, accuracy: 0.001)
        XCTAssertEqual(mid.y, (sampleSource.avatar.midY + sampleDestination.avatar.midY) / 2, accuracy: 0.001)
    }

    func testCanMorphRejectsScrolledOffScreenHeaderAndReduceMotion() {
        XCTAssertTrue(
            BotDetailsHeroMotion.canMorph(
                source: sampleSource,
                destination: sampleDestination,
                containerFrame: phoneBounds,
                reduceMotion: false
            )
        )
        XCTAssertFalse(
            BotDetailsHeroMotion.canMorph(
                source: sampleSource,
                destination: sampleDestination,
                containerFrame: phoneBounds,
                reduceMotion: true
            )
        )

        var scrolledOff = sampleDestination
        scrolledOff.avatar = CGRect(x: 163, y: -90, width: 64, height: 64)
        XCTAssertFalse(
            BotDetailsHeroMotion.canMorph(
                source: sampleSource,
                destination: scrolledOff,
                containerFrame: phoneBounds,
                reduceMotion: false
            ),
            "Dismissing when the Bot Details header has scrolled off-screen must not fly from above the viewport"
        )

        XCTAssertEqual(BotDetailsHeroMotion.editBadgeOpacity(expansion: 0.5), 0)
        XCTAssertEqual(BotDetailsHeroMotion.editBadgeOpacity(expansion: 1.0), 1)
    }

    func testMidFlightReversalAndImmediateDismissMaintainCleanState() async throws {
        let coordinator = BotDetailsHeroCoordinator()
        coordinator.updateHeroLayerFrame(phoneBounds)
        coordinator.updateSourceAvatarFrame(sampleSource.avatar, for: "bot-a")
        coordinator.updateSourceNameFrame(sampleSource.name, for: "bot-a")

        coordinator.present(botID: "bot-a", focusesName: false, reduceMotion: false)
        coordinator.updateDestinationAvatarFrame(sampleDestination.avatar, for: "bot-a", editableFace: false)
        coordinator.updateDestinationNameFrame(sampleDestination.name, for: "bot-a")
        XCTAssertFalse(coordinator.destinationUsesEditableFace, "Group / read-only bots record static icon destination")

        let opened = await waitUntil(timeout: 2.0) { coordinator.phase == .open }
        XCTAssertTrue(opened)

        // Start closing, then interrupt by tapping open again mid-flight.
        coordinator.dismiss(reduceMotion: false)
        XCTAssertEqual(coordinator.phase, .closing)
        coordinator.present(botID: "bot-a", focusesName: false, reduceMotion: false)
        let reopened = await waitUntil(timeout: 2.0) { coordinator.phase == .open }
        XCTAssertTrue(reopened, "Mid-dismiss tap must reverse cleanly back to .open")
        XCTAssertEqual(coordinator.focusReturnVersion, 0, "Interrupted close must not falsely fire focus return")

        // Immediate dismissal (e.g., opening a connected thread or deleting bot) resets cleanly.
        coordinator.dismissImmediately()
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertNil(coordinator.presentedBotID)
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(coordinator.focusReturnVersion, 0)
    }

    func testInteractiveDragThresholdsAndVelocityForEdgeSwipeAndPullDown() {
        let size = phoneBounds.size

        // Small slow edge swipe cancels back to open.
        XCTAssertFalse(
            BotDetailsHeroMotion.shouldDismiss(
                translation: CGSize(width: 40, height: 0),
                predictedEndTranslation: CGSize(width: 50, height: 0),
                velocity: CGSize(width: 80, height: 0),
                axis: .leadingEdgeSwipe,
                containerSize: size
            )
        )
        // Quick edge flick dismisses even over a short distance.
        XCTAssertTrue(
            BotDetailsHeroMotion.shouldDismiss(
                translation: CGSize(width: 32, height: 0),
                predictedEndTranslation: CGSize(width: 90, height: 0),
                velocity: CGSize(width: 900, height: 0),
                axis: .leadingEdgeSwipe,
                containerSize: size
            )
        )
        // Pull-down past threshold dismisses.
        XCTAssertTrue(
            BotDetailsHeroMotion.shouldDismiss(
                translation: CGSize(width: 0, height: 120),
                predictedEndTranslation: CGSize(width: 0, height: 130),
                velocity: CGSize(width: 0, height: 100),
                axis: .pullDown,
                containerSize: size
            )
        )
        // Upward drag clamps progress to 0.
        XCTAssertEqual(
            BotDetailsHeroMotion.dragProgress(
                translation: CGSize(width: 0, height: -60),
                axis: .pullDown,
                containerSize: size
            ),
            0
        )
    }

    func testCoordinatorLifecycleVisibilityInvariantsAndInteractiveDismiss() async throws {
        let coordinator = BotDetailsHeroCoordinator()
        coordinator.updateHeroLayerFrame(phoneBounds)
        coordinator.updateSourceAvatarFrame(sampleSource.avatar, for: "bot-a")
        coordinator.updateSourceNameFrame(sampleSource.name, for: "bot-a")

        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertFalse(coordinator.hidesSourceElements(for: "bot-a", reduceMotion: false))
        XCTAssertFalse(coordinator.showsHeroFlightLayer(reduceMotion: false))

        var willDismissCount = 0
        coordinator.onWillDismiss = { willDismissCount += 1 }

        // Open begins in .preparing while waiting for destination header frames.
        coordinator.present(botID: "bot-a", focusesName: false, reduceMotion: false)
        XCTAssertEqual(coordinator.phase, .preparing)
        XCTAssertTrue(coordinator.hidesSourceElements(for: "bot-a", reduceMotion: false))
        XCTAssertTrue(coordinator.hidesDestinationElements(for: "bot-a", reduceMotion: false))
        XCTAssertTrue(coordinator.showsHeroFlightLayer(reduceMotion: false))

        // Destination reports its avatar + name rects -> advances to .opening and settles .open.
        coordinator.updateDestinationAvatarFrame(sampleDestination.avatar, for: "bot-a", editableFace: true)
        coordinator.updateDestinationNameFrame(sampleDestination.name, for: "bot-a")

        let opened = await waitUntil(timeout: 2.0) { coordinator.phase == .open }
        XCTAssertTrue(opened, "Coordinator should settle in .open after destination geometry reports")
        XCTAssertTrue(coordinator.isExpanded)
        XCTAssertFalse(coordinator.showsHeroFlightLayer(reduceMotion: false), "Settled open hands off to real interactive header")
        XCTAssertFalse(coordinator.hidesDestinationElements(for: "bot-a", reduceMotion: false))

        // Interactive drag activates the hero layer and reduces effective expansion.
        coordinator.updateInteractiveDismiss(translation: CGSize(width: 90, height: 0), axis: .leadingEdgeSwipe)
        XCTAssertTrue(coordinator.isInteractiveDismissing)
        XCTAssertEqual(willDismissCount, 1, "Starting interactive dismiss flushes edits once")
        XCTAssertTrue(coordinator.showsHeroFlightLayer(reduceMotion: false))
        XCTAssertTrue(coordinator.hidesDestinationElements(for: "bot-a", reduceMotion: false))
        XCTAssertLessThan(coordinator.effectiveExpansion, 1.0)

        // Small release cancels back to .open cleanly.
        coordinator.endInteractiveDismiss(
            translation: CGSize(width: 30, height: 0),
            predictedEndTranslation: CGSize(width: 40, height: 0),
            velocity: CGSize(width: 40, height: 0),
            axis: .leadingEdgeSwipe,
            reduceMotion: false
        )
        XCTAssertEqual(coordinator.phase, .open)
        XCTAssertFalse(coordinator.isInteractiveDismissing)
        XCTAssertEqual(coordinator.dragProgress, 0)

        // Flick past threshold dismisses cleanly back to .idle and bumps focus return.
        coordinator.updateInteractiveDismiss(translation: CGSize(width: 140, height: 0), axis: .leadingEdgeSwipe)
        coordinator.endInteractiveDismiss(
            translation: CGSize(width: 140, height: 0),
            predictedEndTranslation: CGSize(width: 240, height: 0),
            velocity: CGSize(width: 900, height: 0),
            axis: .leadingEdgeSwipe,
            reduceMotion: false
        )
        XCTAssertEqual(coordinator.phase, .closing)
        let closed = await waitUntil(timeout: 2.0) { coordinator.phase == .idle }
        XCTAssertTrue(closed, "Dismiss should settle cleanly in .idle")
        XCTAssertEqual(coordinator.focusReturnBotID, "bot-a")
        XCTAssertEqual(coordinator.focusReturnVersion, 1)
        XCTAssertFalse(coordinator.hidesSourceElements(for: "bot-a", reduceMotion: false))
    }

    func testCoordinatorReduceMotionNeverShowsFlyingHeroLayer() async throws {
        let coordinator = BotDetailsHeroCoordinator()
        coordinator.updateHeroLayerFrame(phoneBounds)
        coordinator.updateSourceAvatarFrame(sampleSource.avatar, for: "bot-a")
        coordinator.updateSourceNameFrame(sampleSource.name, for: "bot-a")

        coordinator.present(botID: "bot-a", focusesName: true, reduceMotion: true)
        XCTAssertFalse(coordinator.showsHeroFlightLayer(reduceMotion: true))
        XCTAssertFalse(coordinator.hidesDestinationElements(for: "bot-a", reduceMotion: true))

        let opened = await waitUntil(timeout: 2.0) { coordinator.phase == .open }
        XCTAssertTrue(opened)
        XCTAssertTrue(coordinator.focusesName)
        XCTAssertFalse(coordinator.showsHeroFlightLayer(reduceMotion: true))

        coordinator.dismiss(reduceMotion: true)
        XCTAssertFalse(coordinator.showsHeroFlightLayer(reduceMotion: true))
        let closed = await waitUntil(timeout: 2.0) { coordinator.phase == .idle }
        XCTAssertTrue(closed)
    }

    func testInPlaceHeroHostMountsWithoutModalSheetAndMeasuresBothHeaderPairs() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let fixture = #"""
        {"bots":[
         {"id":"bot-hero","kind":"bot","name":"Planner","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"idle","updated_at":"2026-10-11T09:30:00Z","agent":"codex"}
        ]}
        """#
        StubBackendURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/bots"):
                return (200, Data(fixture.utf8))
            case ("GET", "/v1/bots/bot-hero/activity"):
                return (200, Data(#"{"items":[],"owed":[],"started":{}}"#.utf8))
            case ("GET", "/v1/loops"):
                return (200, Data(#"{"loops":[]}"#.utf8))
            case ("GET", "/v1/bots/bot-hero/files"):
                return (200, Data(#"{"files":[]}"#.utf8))
            case ("GET", "/v1/sessions/bot-hero/messages"):
                return (200, Data(#"{"session":{"id":"bot-hero","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-11T08:00:00Z","updated_at":"2026-10-11T09:30:00Z","last_attention_at":"2026-10-11T09:30:00Z"},"messages":[],"events":[]}"#.utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        defer {
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotDetailsHeroHostTests.\(UUID().uuidString)"))
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let connectError = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).hero.invalid/#/connect?key=test-root")
        XCTAssertNil(connectError)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        let navigation = NavigationStore(defaults: defaults)
        await bots.refresh()
        XCTAssertNotNil(bots.bot("bot-hero"))

        let coordinator = BotDetailsHeroCoordinator()
        let root = NavigationStack {
            BotChatView(botID: "bot-hero")
        }
        .environment(coordinator)
        .botDetailsHeroHost(coordinator: coordinator)
        .environment(connection)
        .environment(bots)
        .environment(sessions)
        .environment(streams)
        .environment(navigation)
        .environment(AppPreferences(defaults: defaults))
        .environment(WorkspaceFileStore(connection: connection))
        .environment(ThreadContextStore(connection: connection))
        .environment(SkillCatalogStore(connection: connection))

        let (window, host) = try showInWindow(root, size: phoneBounds.size)
        defer {
            streams.clear()
            window.isHidden = true
            window.rootViewController = nil
            bots.reset()
            sessions.reset()
            connection.signOut()
        }

        // Wait for BotChatView's toolbar pill to measure both avatar and name frames.
        let sourceMeasured = await waitUntil(timeout: 3.0) {
            coordinator.present(botID: "bot-hero", focusesName: false, reduceMotion: false)
            if coordinator.activeSource.isValid {
                return true
            }
            coordinator.dismissImmediately()
            return false
        }
        XCTAssertTrue(sourceMeasured, "BotChatView top bar must measure both avatar and name rects before morphing")

        // Verify Bot Details opens in-place (no UIKit modal sheet) and measures
        // both destination avatar and destination name below the top bar.
        let opened = await waitUntil(timeout: 3.0) {
            coordinator.phase == .open && coordinator.activeDestination.isValid
        }
        XCTAssertTrue(opened, "In-place hero host must measure destination avatar and name and settle .open")
        XCTAssertNil(host.presentedViewController, "Bot Details must render in-place instead of presenting a UIKit sheet")
        XCTAssertGreaterThan(
            coordinator.activeDestination.avatar.width,
            coordinator.activeSource.avatar.width,
            "Destination avatar must be larger than the top bar icon"
        )
        XCTAssertGreaterThan(
            coordinator.activeDestination.avatar.midY,
            coordinator.activeSource.avatar.midY,
            "Destination avatar must sit below the chat top bar"
        )
        XCTAssertGreaterThan(
            coordinator.activeDestination.name.midY,
            coordinator.activeSource.name.midY,
            "Destination name must sit below the chat top bar"
        )
        XCTAssertTrue(
            coordinator.canMorphActiveTransition(reduceMotion: false),
            "Both avatar and name must be morphable in the live window hierarchy"
        )

        // Dismiss reverses smoothly back to .idle and returns accessibility focus.
        coordinator.dismiss(reduceMotion: false)
        let dismissed = await waitUntil(timeout: 3.0) { coordinator.phase == .idle }
        XCTAssertTrue(dismissed, "Dismissing Bot Details must cleanly return to .idle")
        XCTAssertEqual(coordinator.focusReturnBotID, "bot-hero")
    }

    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }
}
