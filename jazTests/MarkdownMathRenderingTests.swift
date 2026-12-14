import XCTest
import iosMath
@testable import jaz

final class MarkdownMathRenderingTests: XCTestCase {
    @MainActor
    func testBoxedResultKeepsTheIntegralAndReservesSpaceForTheFrame() async throws {
        let integral = #"\int_{-\infty}^{\infty}\frac{\sin x}{x}\,dx="#
        let boxed = integral + #"\boxed{\pi}."#
        let plain = integral + #"\pi."#
        let text = #"""
            \[
            \#(boxed)
            \]

            \[
            \#(plain)
            \]
            """#
        let (window, _) = try showInWindow(MarkdownText(text: text), size: CGSize(width: 375, height: 240))
        defer { window.isHidden = true }
        let ready = await layoutSettles(window) { window.descendants(of: MTMathUILabel.self).count == 2 }
        XCTAssertTrue(ready)
        attachPicture(of: window, named: "integrals")

        func equation(_ source: String) throws -> MTMathListDisplay {
            let label = try XCTUnwrap(window.descendants(of: MTMathUILabel.self).first { $0.accessibilityLabel == source })
            XCTAssertNil(label.error)
            return try XCTUnwrap(label.displayList)
        }

        let result = try equation(boxed)
        XCTAssertTrue(result.subDisplays.contains { $0 is MTFractionDisplay })
        XCTAssertGreaterThan(result.width, try equation(plain).width)
    }
}
