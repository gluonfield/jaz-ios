import UIKit
import XCTest
@testable import jaz

/// Tool activity draws desktop's Lucide glyphs: a run shows the glyph of the
/// first category desktop ranks among its calls, each call on the rail the
/// glyph of its own category, and every glyph is a vector the app bundles.
final class ToolActivityIconTests: XCTestCase {
    func testRunShowsDesktopsGlyphForItsLeadingCategory() {
        // Desktop's ranking, highest first.
        let ranked: [(ACPToolCall, LucideIcon)] = [
            (ACPToolCall(id: "edit", toolName: "Edit"), .filePenLine),
            (ACPToolCall(id: "read", toolName: "Read"), .folderOpen),
            (ACPToolCall(id: "command", toolName: "Bash"), .squareTerminal),
            (ACPToolCall(id: "web", toolName: "WebSearch"), .globe),
            (ACPToolCall(id: "grep", toolName: "Grep"), .search),
            (ACPToolCall(id: "image", toolName: "view_image"), .image),
            (ACPToolCall(id: "agent", toolName: "codex.spawnAgent"), .bot),
            (ACPToolCall(id: "tool", toolName: "memory_search"), .circleEllipsis)
        ]
        for index in ranked.indices {
            let run = ranked[index...].map(\.0).reversed()
            XCTAssertEqual(ToolRendering.runIcon(Array(run)), ranked[index].1, "A run led by \(ranked[index].0.id)")
        }
        XCTAssertEqual(ToolRendering.runIcon([ACPToolCall(id: "fetch", toolName: "WebFetch")]), .globe)
    }

    func testCallsOnTheRailShowTheirOwnCategorysGlyph() {
        let calls: [(ACPToolCall, LucideIcon)] = [
            (ACPToolCall(id: "edit", toolName: "Edit"), .filePenLine),
            (ACPToolCall(id: "read", toolName: "Read"), .fileText),
            (ACPToolCall(id: "command", toolName: "Bash"), .squareTerminal),
            (ACPToolCall(id: "web", toolName: "WebSearch"), .search),
            (ACPToolCall(id: "fetch", toolName: "WebFetch"), .globe),
            (ACPToolCall(id: "grep", toolName: "Grep"), .search),
            (ACPToolCall(id: "image", toolName: "view_image"), .image),
            (ACPToolCall(id: "agent", toolName: "codex.spawnAgent"), .bot),
            (ACPToolCall(id: "tool", toolName: "memory_search"), .circleEllipsis)
        ]
        for (call, icon) in calls {
            XCTAssertEqual(ToolRendering.presentation(for: call).category.icon, icon, call.id)
        }
    }

    func testEveryGlyphIsABundledTemplateVectorThatDraws() throws {
        for icon in LucideIcon.allCases {
            let image = try XCTUnwrap(UIImage(named: icon.assetName), "\(icon.assetName) is not in the asset catalog")
            XCTAssertEqual(image.renderingMode, .alwaysTemplate, icon.assetName)
            XCTAssertEqual(image.size, CGSize(width: 24, height: 24), icon.assetName)
            XCTAssertGreaterThan(inkCoverage(image), 0.04, "\(icon.assetName) draws nothing")
        }
    }

    /// The share of a 48-point square the glyph covers, drawn black on white.
    private func inkCoverage(_ image: UIImage) -> Double {
        let side = 48
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let drawn = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            image.withTintColor(.black).draw(in: bounds)
        }
        guard let cgImage = drawn.cgImage,
              cgImage.bitsPerPixel == 32,
              let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data)
        else { return 0 }
        // Byte 1 of each pixel is a colour channel in every 32-bit layout an
        // opaque renderer uses.
        var covered = 0
        for y in 0..<cgImage.height {
            for x in 0..<cgImage.width where bytes[y * cgImage.bytesPerRow + x * 4 + 1] < 128 {
                covered += 1
            }
        }
        return Double(covered) / Double(side * side)
    }
}
