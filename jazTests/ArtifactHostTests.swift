import SwiftUI
import WebKit
import XCTest
@testable import jaz

/// The host every widget and artifact page runs in: the theme tokens reach
/// both, and the widget styles reach only a widget, as on desktop.
@MainActor
final class ArtifactHostTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    func testAnHTMLWidgetGetsTheTokensAndTheWidgetStyles() async throws {
        let web = try await show("<button>Go</button><input><svg viewBox=\"0 0 10 10\"></svg>")
        let styled = await web.value(of: elementProbe, becomes: "true true block true 16px")
        XCTAssertTrue(styled)
    }

    func testAnSVGWidgetGetsTheWidgetStyles() async throws {
        let web = try await show("<svg viewBox=\"0 0 100 20\"><text class=\"t\" y=\"14\">Load</text></svg>")
        let styled = await web.value(of: svgProbe, becomes: "block 14px true")
        XCTAssertTrue(styled)
    }

    func testAPageGetsOnlyTheTokensBeneathItsOwnStyles() async throws {
        let page = "<!doctype html><html><head><style>:root{--border-radius-xl:3px}</style></head><body><button>Go</button><input><svg viewBox=\"0 0 10 10\"></svg></body></html>"
        let web = try await show(page)
        let styled = await web.value(of: elementProbe, becomes: "false false inline true 3px")
        XCTAssertTrue(styled)
    }

    /// Whether the button and input have the widget heights, the SVG's
    /// display, whether a token resolved, and the extra-large radius.
    private let elementProbe = """
    (() => {
      const root = getComputedStyle(document.documentElement);
      const style = (selector) => getComputedStyle(document.querySelector(selector));
      return [
        style('button').minHeight === '40px',
        style('input').minHeight === '36px',
        style('svg').display,
        root.getPropertyValue('--color-text-success').trim() !== '',
        root.getPropertyValue('--border-radius-xl').trim()
      ].join(' ');
    })()
    """

    private let svgProbe = """
    (() => {
      const root = getComputedStyle(document.documentElement);
      return [
        getComputedStyle(document.querySelector('svg')).display,
        getComputedStyle(document.querySelector('.t')).fontSize,
        root.getPropertyValue('--color-text-success').trim() !== ''
      ].join(' ');
    })()
    """

    private func show(_ code: String) async throws -> WKWebView {
        let shown = try showInWindow(ArtifactWebView(code: code, error: .constant(nil)), size: CGSize(width: 390, height: 650)).window
        window = shown
        return try await findWebView(in: shown)
    }
}
