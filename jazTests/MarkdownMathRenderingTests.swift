import XCTest
import iosMath

@testable import jaz

@MainActor
final class MarkdownMathRenderingTests: XCTestCase {
    func testBoxedIntegralDrawsAFrameAroundTheResult() async throws {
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

        func equation(_ source: String) throws -> MTMathUILabel {
            let label = try XCTUnwrap(window.descendants(of: MTMathUILabel.self).first { $0.accessibilityLabel == source })
            XCTAssertNil(label.error)
            return label
        }

        let label = try equation(boxed)
        let line = try XCTUnwrap(label.displayList)
        XCTAssertTrue(line.subDisplays.contains { $0 is MTFractionDisplay })
        XCTAssertGreaterThan(line.width, try XCTUnwrap(equation(plain).displayList).width)

        try assertFrame(in: label)
    }

    func testBoxedFractionAtEndOfLineFitsInsideTheLabel() throws {
        let label = LatexLabel()
        label.setExpression(#"\left(x\right)=\boxed{\frac{1}{2}}"#)
        label.sizeToFit()
        label.layoutIfNeeded()
        try assertFrame(in: label)
    }

    private func assertFrame(in label: MTMathUILabel) throws {
        let line = try XCTUnwrap(label.displayList)
        let result = try XCTUnwrap(line.subDisplays.last { $0 is MTInnerDisplay })
        let bounds = result.displayBounds().offsetBy(dx: line.position.x, dy: line.position.y)
        let margin = label.fontSize / 3
        let horizontal = bounds.insetBy(dx: -margin, dy: 0)
        let vertical = bounds.insetBy(dx: 0, dy: -margin)
        let edges: [(CGRect, CGRectEdge)] = [
            (horizontal, .minXEdge), (horizontal, .maxXEdge), (vertical, .minYEdge), (vertical, .maxYEdge),
        ]
        for (area, edge) in edges {
            let strip = area.divided(atDistance: margin / 2, from: edge).slice
            let image = UIGraphicsImageRenderer(bounds: strip).image { context in
                context.cgContext.clip(to: label.bounds)
                label.draw(label.bounds)
            }
            let pixels = try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
            XCTAssertTrue(pixels.contains { $0 != 0 }, "Missing frame at \(edge)")
        }
    }
}
