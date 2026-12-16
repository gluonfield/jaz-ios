import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// What a list shows where it passes up under its title: the transcript's
/// fade into the background, never the system's blur and wash.
@MainActor
final class TopEdgeFadeTests: XCTestCase {
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var services: AppServices!
    private var window: UIWindow?

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "TopEdgeFadeTests.\(UUID().uuidString)"))
        StubBackendURLProtocol.handler = { request in
            (200, Data(Self.body(for: request.url?.path ?? "").utf8))
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await services.connection.connect(rawURL: "https://\(UUID().uuidString).fade.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        services.connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    /// Scrolled, a list is gone behind the status bar, part faded under the
    /// title and whole where its own area begins.
    func testAScrolledListFadesOutUnderItsTitle() async throws {
        let shown = try showInWindow(
            NavigationStack {
                ScrollView {
                    Color.red
                        .frame(height: 3000)
                }
                .jazTopEdgeFade()
                .background(JazTheme.bg)
                .navigationTitle("Bots")
                .navigationBarTitleDisplayMode(.inline)
            },
            size: CGSize(width: 402, height: 874)
        ).window
        window = shown
        var list: UIScrollView?
        let settled = await layoutSettles(shown) {
            list = shown.descendants(of: UIScrollView.self).first
            return (list?.contentSize.height ?? 0) >= 3000
        }
        XCTAssertTrue(settled)
        let scroll = try XCTUnwrap(list)
        scroll.setContentOffset(CGPoint(x: 0, y: 1000), animated: false)
        let chrome = scroll.adjustedContentInset.top
        XCTAssertGreaterThan(chrome, 40, "The title must inset the list")
        XCTAssertTrue(scroll.topEdgeEffect.isHidden, "The system must draw no blur or wash over the list")

        // Sampled to the left of the centred title.
        let image = shown.picture()
        let atTheTop = try image.redness(at: CGPoint(x: 40, y: 2))
        let midFade = try image.redness(at: CGPoint(x: 40, y: chrome - 20))
        let below = try image.redness(at: CGPoint(x: 40, y: chrome + 20))
        XCTAssertLessThan(atTheTop, 10, "The list showed behind the status bar")
        XCTAssertGreaterThan(midFade, 40, "The list was cut off instead of fading")
        XCTAssertLessThan(midFade, 110, "The list did not fade under the title")
        XCTAssertGreaterThan(below, 150, "The fade reached into the list's own area")
    }

    /// Chats, Bots, All threads, the feed and the Artifacts library all scroll
    /// under their titles without the system's edge effect.
    func testEveryHomeListHidesTheSystemEdgeEffect() async throws {
        let shown = try showInWindow(
            AppShellView()
                .environment(services: services)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15)),
            size: CGSize(width: 402, height: 874)
        ).window
        window = shown
        await services.bots.refresh()
        await services.appLibrary.refresh()
        let navigation = services.navigation
        let pages: [(name: String, rows: String, open: () -> Void)] = [
            ("Chats", "Thread 1", { navigation.showHome(.chats) }),
            ("Bots", "Bot 7", { navigation.showHome(.bots) }),
            ("All threads", "Thread 1", { navigation.showAllThreads() }),
            ("Feed", "Feed thread 1", { navigation.showFeed() }),
            ("Artifacts", "Published app 1", { navigation.showAppLibrary() }),
        ]
        for page in pages {
            navigation.route = nil
            page.open()
            let words = try await recognizedText(in: shown, showing: page.rows)
            XCTAssertTrue(words.contains(page.rows), "\(page.name) shows its rows: \(words)")
            let stack = try XCTUnwrap(shown.descendants(of: UINavigationBar.self).first?.delegate as? UINavigationController)
            let lists = try XCTUnwrap(stack.topViewController?.view.descendants(of: UIScrollView.self))
            XCTAssertFalse(lists.isEmpty, "\(page.name) scrolls")
            let washed = lists.filter { !$0.topEdgeEffect.isHidden }.map { "\(type(of: $0)) \($0.frame) content \($0.contentSize)" }
            XCTAssertEqual(washed, [], "\(page.name) still draws the system edge effect")
        }
    }

    /// All threads has the navigation bar's title, count, back button and
    /// new chat button, and no header of its own under them.
    func testAllThreadsUsesTheNavigationBarAlone() async throws {
        let shown = try showInWindow(
            AppShellView()
                .environment(services: services)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15)),
            size: CGSize(width: 402, height: 874)
        ).window
        window = shown
        services.navigation.showAllThreads()
        var bar: UINavigationBar?
        let settled = await layoutSettles(shown, within: .seconds(6)) {
            bar = shown.descendants(of: UINavigationBar.self).first
            return bar?.items?.map(\.title) == ["Chats", "All threads"] && !self.services.sessions.sessionItems.isEmpty
        }
        XCTAssertTrue(settled, "\(bar?.items?.map(\.title) ?? [])")
        XCTAssertEqual(bar?.topItem?.subtitle, "12 threads")
        let trailing = bar?.topItem?.trailingItemGroups.flatMap(\.barButtonItems).compactMap(\.image?.description) ?? []
        XCTAssertEqual(trailing.count, 1, "New chat is the bar's only button: \(trailing)")
        XCTAssertTrue(trailing.first?.contains("symbol(system: plus)") == true, "\(trailing)")

        let words = try await recognizedText(in: shown, showing: "Thread 1")
        XCTAssertEqual(words.components(separatedBy: "All threads").count - 1, 1, "The title is drawn once: \(words)")
    }

    private static func body(for path: String) -> String {
        switch path {
        case "/v1/threads":
            let rows = (0..<12).map { index in
                #"{"id":"s\#(index)","slug":"s-\#(index)","title":"Thread \#(index + 1)","status":"idle","runtime":"acp","created_at":"2026-11-28T09:00:00Z","updated_at":"2026-11-28T10:00:00Z","last_attention_at":"2026-11-28T10:00:00Z"}"#
            }
            return #"{"threads":[\#(rows.joined(separator: ","))]}"#
        case "/v1/bots":
            let rows = (0..<12).map { index in
                #"{"id":"bot-\#(index)","kind":"bot","name":"Bot \#(index + 1)","avatar":{"shape":"circle","color":"gray"},"unread":false,"status":"idle","updated_at":"2026-10-11T09:00:00Z"}"#
            }
            return #"{"bots":[\#(rows.joined(separator: ","))]}"#
        case "/v1/feed":
            let rows = (0..<8).map { index in
                #"{"id":"s\#(index)","slug":"s-\#(index)","title":"Feed thread \#(index + 1)","last_message":{"role":"assistant","text":"A reply","created_at":"2026-11-28T10:00:00Z"}}"#
            }
            return #"{"items":[\#(rows.joined(separator: ","))]}"#
        case "/v1/apps":
            let rows = (0..<12).map { index in
                #"{"id":"app_\#(index)","title":"Published app \#(index + 1)","kind":"artifact","visibility":"private","current_version":1,"is_owner":true}"#
            }
            return #"{"apps":[\#(rows.joined(separator: ","))]}"#
        case "/v1/projects":
            return #"{"projects":[]}"#
        case "/v1/mcp/apps":
            return #"{"entrypoints":[]}"#
        case "/v1/plugins":
            return #"{"plugins":[]}"#
        case "/v1/skills":
            return #"{"skills":[]}"#
        default:
            return "{}"
        }
    }
}
