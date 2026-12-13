import XCTest
import SwiftUI
@testable import jaz

final class MCPAppsTests: XCTestCase {
    /// Sidebar icons are drawn by the web, as SVG images in markdown are.
    @MainActor
    func testAnSVGIconIsDrawnAtItsSide() async throws {
        // A fresh icon each run, so the drawing is never read back from disk.
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><!-- \#(UUID().uuidString) --><rect width="24" height="24" fill="red"/></svg>"#
        let icon = "data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())"
        let drawn = await MCPAppIconRenderer.shared.image(for: icon, side: 20)
        let image = try XCTUnwrap(drawn)

        XCTAssertEqual(image.size, CGSize(width: 20, height: 20))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let middle = CGRect(x: (image.cgImage?.width ?? 0) / 2, y: (image.cgImage?.height ?? 0) / 2, width: 1, height: 1)
        let centre = try XCTUnwrap(image.cgImage?.cropping(to: middle))
        context?.draw(centre, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel[3], 255, "The icon's filled square should cover its centre")

        let iconView = ActivityIcon(fallback: .layoutDashboard, pluginIcon: icon, size: 24)
            .foregroundStyle(.gray)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        let shown = try showInWindow(iconView, size: CGSize(width: 240, height: 240))
        defer { shown.window.isHidden = true }
        let colorPreserved = await layoutSettles(shown.window) {
            let red = try? shown.window.picture().redness(at: CGPoint(x: 120, y: 120))
            return (red ?? 0) > 180
        }
        if !colorPreserved { add(XCTAttachment(image: shown.window.picture())) }
        XCTAssertTrue(colorPreserved)
    }

    // The shape of a live GET /v1/mcp/apps response (icons shortened), plus a
    // file viewer, which belongs in no sidebar.
    func testEntrypointsDecodeFromTheBackendAndKeepOnlySidebarApps() throws {
        let json = """
        {"entrypoints": [
          {"server_id": "crm:https-crm-jaz-chat-mcp-54d2d9e7", "tool": "show_crm", "type": "global", "title": "Customers", "icon": "data:image/svg+xml;base64,PHN2Zy8+"},
          {"server_id": "tasks:https-tasks-jaz-chat-mcp-945e06a3", "tool": "show_tasks", "type": "global", "title": "Tasks"},
          {"server_id": "cad:local", "tool": "view_step", "type": "file", "title": "STEP viewer", "extensions": [".step", ".stp"]}
        ]}
        """
        let response = try JSONDecoder().decode(MCPEntrypointsResponse.self, from: Data(json.utf8))
        let apps = (response.entrypoints ?? []).filter(\.isSidebarApp)

        XCTAssertEqual(apps.map(\.title), ["Customers", "Tasks"])
        XCTAssertEqual(apps[0].id, "crm:https-crm-jaz-chat-mcp-54d2d9e7/show_crm")
        XCTAssertEqual(apps[0].icon, "data:image/svg+xml;base64,PHN2Zy8+")
        XCTAssertNil(apps[1].icon)
    }

    func testAppDeepLinksReadOpenAIPluginLinks() throws {
        let link = try XCTUnwrap(MCPAppDeepLink(XCTUnwrap(URL(string: "codex://plugins/jaz-tasks/app/show_tasks?path=/issue/CAS-3"))))
        XCTAssertEqual(link.tool, "show_tasks")
        XCTAssertEqual(link.path, "/issue/CAS-3")

        let root = try XCTUnwrap(MCPAppDeepLink(XCTUnwrap(URL(string: "chatgpt://plugins/crm/app/show_crm"))))
        XCTAssertEqual(root.path, "/")

        for raw in [
            "https://plugins/crm/app/show_crm",
            "codex://plugins/crm/tool/show_crm",
            "codex://plugins/crm/app/show_crm?path=issue",
            "codex://plugins/app/show_crm",
        ] {
            XCTAssertNil(MCPAppDeepLink(try XCTUnwrap(URL(string: raw))), raw)
        }
    }

    @MainActor
    func testJazAppLinksOpenTheSidebarApp() throws {
        let url = try XCTUnwrap(URL(string: "jaz://apps/crm:https-crm-jaz-chat-mcp-54d2d9e7/show_crm"))
        let link = try XCTUnwrap(JazDeepLink.parse(url))
        let navigation = NavigationStore()
        navigation.open(link)

        XCTAssertEqual(navigation.route, .app(serverID: "crm:https-crm-jaz-chat-mcp-54d2d9e7", tool: "show_crm"))
    }
}
