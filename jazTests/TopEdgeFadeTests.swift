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
        let image = UIGraphicsImageRenderer(bounds: shown.bounds).image { _ in
            shown.drawHierarchy(in: shown.bounds, afterScreenUpdates: true)
        }
        let atTheTop = try redness(of: image, at: CGPoint(x: 40, y: 2))
        let midFade = try redness(of: image, at: CGPoint(x: 40, y: chrome - 20))
        let below = try redness(of: image, at: CGPoint(x: 40, y: chrome + 20))
        XCTAssertLessThan(atTheTop, 10, "The list showed behind the status bar")
        XCTAssertGreaterThan(midFade, 40, "The list was cut off instead of fading")
        XCTAssertLessThan(midFade, 110, "The list did not fade under the title")
        XCTAssertGreaterThan(below, 150, "The fade reached into the list's own area")
    }

    /// Chats, Bots, All threads, the feed and the Apps library all scroll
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
            ("Apps", "Published app 1", { navigation.showAppLibrary() }),
        ]
        for page in pages {
            navigation.route = nil
            page.open()
            var words = ""
            for _ in 0..<40 where !words.contains(page.rows) {
                try await Task.sleep(for: .milliseconds(250))
                words = try recognizedText(in: shown)
            }
            XCTAssertTrue(words.contains(page.rows), "\(page.name) shows its rows: \(words)")
            let lists = shown.descendants(of: UIScrollView.self).filter { $0.window != nil && $0.bounds.height > 400 }
            let list = try XCTUnwrap(lists.last, "\(page.name) scrolls")
            XCTAssertTrue(list.topEdgeEffect.isHidden, "\(page.name) still draws the system edge effect")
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

        var words = ""
        for _ in 0..<40 where !words.contains("Thread 1") {
            try await Task.sleep(for: .milliseconds(250))
            words = try recognizedText(in: shown)
        }
        XCTAssertEqual(words.components(separatedBy: "All threads").count - 1, 1, "The title is drawn once: \(words)")
    }

    /// How much more red than green the picture holds at a point, of 255:
    /// none in the neutral background, most in the list's red fill.
    private func redness(of image: UIImage, at point: CGPoint) throws -> Int {
        let patch = CGRect(x: point.x * image.scale, y: point.y * image.scale, width: 10, height: 10)
        let cropped = try XCTUnwrap(image.cgImage?.cropping(to: patch))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) - Int(pixel[1])
    }

    private static func body(for path: String) -> String {
        switch path {
        case "/v1/sessions":
            let rows = (0..<12).map { index in
                #"{"id":"s\#(index)","slug":"s-\#(index)","title":"Thread \#(index + 1)","status":"idle","runtime":"acp","created_at":"2026-11-28T09:00:00Z","updated_at":"2026-11-28T10:00:00Z","last_attention_at":"2026-11-28T10:00:00Z"}"#
            }
            return #"{"sessions":[\#(rows.joined(separator: ","))]}"#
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
