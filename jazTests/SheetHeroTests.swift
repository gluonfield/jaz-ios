import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class SheetHeroTests: XCTestCase {
    private let phone = CGSize(width: 390, height: 844)

    // MARK: Motion

    func testProgressFollowsTheSheetFromBelowTheScreenToItsRest() {
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 844, restTop: 62, screenBottom: 844), 0)
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 62, restTop: 62, screenBottom: 844), 1)
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 453, restTop: 62, screenBottom: 844), 0.5, accuracy: 0.0001)
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 40, restTop: 62, screenBottom: 844), 1, "Pulled above its rest")
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 900, restTop: 62, screenBottom: 844), 0)
        XCTAssertEqual(SheetHeroMotion.progress(sheetTop: 844, restTop: 844, screenBottom: 844), 0, "A sheet with nowhere to rise")
    }

    /// A long name is cut short sooner in the panel's larger type than in the bar's.
    func testCopiesLeaveTheSourceAndArriveOnTheDestinationAsOnePicture() {
        let source = CGRect(x: 96, y: 72, width: 215, height: 18)
        let destination = CGRect(x: 72, y: 206, width: 246, height: 26)

        let start = SheetHeroMotion.poses(source: source, destination: destination, progress: 0)
        XCTAssertEqual(start.source, .init(center: CGPoint(x: source.midX, y: source.midY), scale: 1, opacity: 1))
        XCTAssertEqual(start.destination.opacity, 0)

        let midway = SheetHeroMotion.poses(source: source, destination: destination, progress: 0.5)
        XCTAssertEqual(midway.source.opacity, 0, "The trade is over while the copies are still near the screen's place")
        XCTAssertEqual(midway.destination.opacity, 1)

        let end = SheetHeroMotion.poses(source: source, destination: destination, progress: 1)
        XCTAssertEqual(end.destination, .init(center: CGPoint(x: destination.midX, y: destination.midY), scale: 1, opacity: 1))
        XCTAssertEqual(end.source.opacity, 0)

        for step in 0...20 {
            let poses = SheetHeroMotion.poses(source: source, destination: destination, progress: CGFloat(step) / 20)
            XCTAssertEqual(
                poses.source.center.x - source.width * poses.source.scale / 2,
                poses.destination.center.x - destination.width * poses.destination.scale / 2,
                accuracy: 0.0001,
                "Both copies start at the same left edge"
            )
            XCTAssertEqual(poses.source.center.y, poses.destination.center.y)
            XCTAssertEqual(
                source.height * poses.source.scale,
                destination.height * poses.destination.scale,
                accuracy: 0.0001,
                "Both copies are drawn the same height"
            )
            XCTAssertTrue(
                poses.source.opacity == 1 || poses.destination.opacity == 1,
                "One copy is always solid, so the pair never thins out mid-flight"
            )
        }
    }

    /// The chat's bar holds the face beside the name; the panel stacks them.
    func testAFaceAndNameSideBySideStackWithoutCrossing() {
        let barFace = CGRect(x: 154, y: 70, width: 22, height: 22)
        let barName = CGRect(x: 182, y: 72, width: 58, height: 18)
        let panelFace = CGRect(x: 163, y: 128, width: 64, height: 64)
        let panelName = CGRect(x: 152, y: 206, width: 86, height: 26)

        for step in 0...100 {
            let progress = CGFloat(step) / 100
            let face = SheetHeroMotion.poses(source: barFace, destination: panelFace, progress: progress).source
            let name = SheetHeroMotion.poses(source: barName, destination: panelName, progress: progress).source
            let radius = barFace.height * face.scale / 2
            let nameSize = CGSize(width: barName.width * name.scale, height: barName.height * name.scale)
            let nearestX = max(name.center.x - nameSize.width / 2, min(face.center.x, name.center.x + nameSize.width / 2))
            let nearestY = max(name.center.y - nameSize.height / 2, min(face.center.y, name.center.y + nameSize.height / 2))
            let distance = hypot(nearestX - face.center.x, nearestY - face.center.y)
            XCTAssertGreaterThanOrEqual(distance, radius, "The name runs into the face at \(progress)")
        }
    }

    // MARK: A real sheet

    func testCopiesFlyWithARealSheetBetweenTheMarkedViewsAndLeaveNothingBehind() async throws {
        let stage = Stage()
        let (window, host) = try showInWindow(StageView(stage: stage), size: phone)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let flights = FlightLog(stage.hero)
        let sourceMeasured = await waitUntil { stage.source.view?.window != nil }
        XCTAssertTrue(sourceMeasured)
        let sourceFrame = try XCTUnwrap(stage.source.frame(in: window))

        stage.showsSheet = true
        let tookOff = await waitUntil { stage.hero.isFlying && self.copies(in: window).count == 2 }
        XCTAssertTrue(tookOff, "Both copies fly once the sheet's content is laid out")
        XCTAssertNotNil(host.presentedViewController?.sheetPresentationController, "The sheet is the system's")

        var lastCopyFrame = CGRect.zero
        let landed = await waitUntil {
            if let copy = self.copies(in: window).last {
                lastCopyFrame = copy.frame
            }
            return !stage.hero.isFlying
        }
        XCTAssertTrue(landed)
        let destinationFrame = try XCTUnwrap(stage.destination.frame(in: window))
        XCTAssertGreaterThan(destinationFrame.midY, sourceFrame.midY)
        XCTAssertEqual(lastCopyFrame.midX, destinationFrame.midX, accuracy: 2)
        XCTAssertEqual(lastCopyFrame.midY, destinationFrame.midY, accuracy: 2)
        XCTAssertEqual(lastCopyFrame.width, destinationFrame.width, accuracy: 2, "The copy lands at the size of its place")
        let clearedAfterLanding = await waitUntil { self.flightLayer(in: window) == nil }
        XCTAssertTrue(clearedAfterLanding, "Nothing of the flight stays over the sheet")

        stage.showsSheet = false
        let returning = await waitUntil { stage.hero.isFlying }
        XCTAssertTrue(returning)
        let docked = await waitUntil {
            if let copy = self.copies(in: window).first {
                lastCopyFrame = copy.frame
            }
            return !stage.hero.isFlying
        }
        XCTAssertTrue(docked)
        XCTAssertEqual(lastCopyFrame.midX, sourceFrame.midX, accuracy: 2)
        XCTAssertEqual(lastCopyFrame.midY, sourceFrame.midY, accuracy: 2)
        XCTAssertEqual(lastCopyFrame.width, sourceFrame.width, accuracy: 2)
        let cleared = await waitUntil { self.flightLayer(in: window) == nil }
        XCTAssertTrue(cleared)
        XCTAssertEqual(flights.seen, [true, false, true, false], "One flight up and one down")
    }

    func testASheetLeavingWithItsPlaceScrolledAwayReturnsTheViewsWithoutAFlight() async throws {
        let stage = Stage()
        let (window, host) = try showInWindow(StageView(stage: stage), size: phone)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let flights = FlightLog(stage.hero)

        stage.showsSheet = true
        let tookOff = await waitUntil { stage.hero.isFlying }
        XCTAssertTrue(tookOff)
        let landed = await waitUntil { !stage.hero.isFlying && host.presentedViewController?.isBeingPresented == false }
        XCTAssertTrue(landed)
        let sheetView = try XCTUnwrap(host.presentedViewController?.view)
        let scroll = try XCTUnwrap(firstScrollView(in: sheetView))
        scroll.setContentOffset(CGPoint(x: 0, y: 600), animated: false)
        scroll.layoutIfNeeded()

        stage.showsSheet = false
        let gone = await waitUntil { host.presentedViewController == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(flights.seen, [true, false], "The views flew up and did not fly down")
    }

    // MARK: The bot's panel

    func testABotsPanelRisesAsASheetAndItsFaceAndNameBothFly() async throws {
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
            case ("GET", "/v1/threads/bot-hero/queue"):
                return (200, Data(ThreadWireFixture.queue().utf8))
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

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SheetHeroTests.\(UUID().uuidString)"))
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

        // A bot just created opens its panel as its chat appears.
        navigation.showBot("bot-hero", naming: true)
        let root = NavigationStack {
            BotChatView(botID: "bot-hero")
        }
        .environment(connection)
        .environment(bots)
        .environment(sessions)
        .environment(sessions.uploads)
        .environment(streams)
        .environment(navigation)
        .environment(AppPreferences(defaults: defaults))
        .environment(WorkspaceFileStore(connection: connection))
        .environment(ThreadContextStore(connection: connection))
        .environment(SkillCatalogStore(connection: connection))
        let (window, host) = try showInWindow(root, size: phone)
        defer {
            streams.clear()
            window.isHidden = true
            window.rootViewController = nil
            bots.reset()
            sessions.reset()
            connection.signOut()
        }

        var mostCopies = 0
        let risen = await waitUntil(timeout: 8) {
            mostCopies = max(mostCopies, self.copies(in: window).count)
            guard let sheet = host.presentedViewController else { return false }
            return !sheet.isBeingPresented && self.copies(in: window).isEmpty && mostCopies > 0
        }
        XCTAssertTrue(risen)
        XCTAssertNotNil(host.presentedViewController?.sheetPresentationController, "The panel is a system sheet")
        XCTAssertEqual(mostCopies, 4, "The face and the name each fly as the bar's copy and the panel's")
    }

    // MARK: Support

    /// The copies in flight over a window, the source's below the destination's.
    private func copies(in window: UIWindow) -> [UIView] {
        flightLayer(in: window)?.subviews.filter { !$0.isHidden } ?? []
    }

    /// The view the copies fly in, drawn over everything in its window.
    private func flightLayer(in window: UIWindow) -> UIView? {
        guard let layer = window.subviews.last, !layer.isUserInteractionEnabled, layer.accessibilityElementsHidden else {
            return nil
        }
        return layer
    }

    private func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView {
            return scroll
        }
        for subview in view.subviews {
            if let scroll = firstScrollView(in: subview) {
                return scroll
            }
        }
        return nil
    }

    private func waitUntil(timeout: TimeInterval = 5, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        return condition()
    }
}

/// A screen with one marked view and a sheet with its place, far apart.
@MainActor
@Observable
private final class Stage {
    var showsSheet = false
    @ObservationIgnored let hero = SheetHero()
    @ObservationIgnored let source = FrameProbe.Box()
    @ObservationIgnored let destination = FrameProbe.Box()
}

private struct StageView: View {
    @Bindable var stage: Stage

    var body: some View {
        VStack {
            Color.red
                .frame(width: 22, height: 22)
                .background(FrameProbe(box: stage.source))
                .sheetHero("mark", .source, in: stage.hero)
            Spacer()
        }
        .sheet(isPresented: $stage.showsSheet) {
            ScrollView {
                VStack(spacing: 0) {
                    Color.red
                        .frame(width: 64, height: 64)
                        .background(FrameProbe(box: stage.destination))
                        .sheetHero("mark", .destination, in: stage.hero)
                        .padding(.top, 80)
                    Color.clear
                        .frame(height: 2000)
                }
                .frame(maxWidth: .infinity)
            }
            .sheetHeroSheet(stage.hero)
        }
    }
}

/// Reports where a view is drawn, for the test to compare a copy against.
private struct FrameProbe: UIViewRepresentable {
    @MainActor
    final class Box {
        weak var view: UIView?

        func frame(in window: UIWindow) -> CGRect? {
            view.map { $0.convert($0.bounds, to: window) }
        }
    }

    let box: Box

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        // The view in place is made first; its copy in flight is made later.
        if box.view == nil {
            box.view = view
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Every take-off and landing of a hero, in order.
@MainActor
private final class FlightLog {
    private(set) var seen: [Bool] = []

    init(_ hero: SheetHero) {
        watch(hero)
    }

    private func watch(_ hero: SheetHero) {
        withObservationTracking {
            _ = hero.isFlying
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.seen.append(hero.isFlying)
                self?.watch(hero)
            }
        }
    }
}
