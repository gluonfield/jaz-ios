import SwiftUI
import UIKit
import WebKit

/// The sidebar apps at the top of the thread list. Phones have no section
/// rail, so the apps ride at the top of the list, as on Jaz's phone layout.
struct SidebarAppRows: View {
    @Environment(MCPAppStore.self) private var apps
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        if !apps.sidebarApps.isEmpty {
            VStack(spacing: 2) {
                ForEach(apps.sidebarApps) { entry in
                    Button {
                        navigation.showApp(entry)
                    } label: {
                        HStack(spacing: 12) {
                            MCPAppIcon(entry: entry, size: 20)
                                .foregroundStyle(JazTheme.ink2)
                            Text(entry.title)
                                .font(.jazSystem(16))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected(entry) ? JazTheme.surface : Color.clear)
                    )
                    .accessibilityLabel(entry.title)
                }
            }
        }
    }

    private func selected(_ entry: MCPEntrypoint) -> Bool {
        navigation.route == .app(serverID: entry.serverID, tool: entry.tool)
    }
}

/// An app's icon drawn as a template in the current foreground style, so it
/// themes like the built-in glyphs; its title's initial stands in when the
/// server publishes none or it can't be drawn.
struct MCPAppIcon: View {
    var entry: MCPEntrypoint
    var size: CGFloat

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if entry.icon == nil || failed {
                Text(entry.title.prefix(1).uppercased())
                    .font(.system(size: (size * 0.72).rounded(), weight: .semibold))
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: entry.icon) {
            guard let icon = entry.icon else { return }
            image = await MCPAppIconRenderer.shared.image(for: icon, side: size)
            failed = image == nil
        }
    }
}

/// Rasterizes server-published icons (SVG data URLs included, which UIKit
/// can't decode) through one off-screen web view, as vector PDF drawn into a
/// template image.
@MainActor
private final class MCPAppIconRenderer: NSObject, WKNavigationDelegate {
    static let shared = MCPAppIconRenderer()

    private var images: [String: UIImage] = [:]
    private var queue: Task<Void, Never>?
    private var loaded: CheckedContinuation<Void, Never>?
    private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.navigationDelegate = self
        return view
    }()

    func image(for icon: String, side: CGFloat) async -> UIImage? {
        let key = "\(side)|\(icon)"
        if let image = images[key] {
            return image
        }
        let previous = queue
        let job = Task { () -> UIImage? in
            await previous?.value
            if let image = images[key] {
                return image
            }
            let image = await render(icon, side: side)
            images[key] = image
            return image
        }
        queue = Task { _ = await job.value }
        return await job.value
    }

    private func render(_ icon: String, side: CGFloat) async -> UIImage? {
        guard icon.hasPrefix("data:image/") || icon.hasPrefix("https://") else { return nil }
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=64">
        <style>html,body{margin:0;background:transparent}img{display:block;width:\(Int(side))px;height:\(Int(side))px}</style>
        </head><body><img alt=""></body></html>
        """
        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
        let decoded = try? await webView.callAsyncJavaScript(
            "const img = document.querySelector('img')\nimg.src = src\nawait img.decode()\nreturn true",
            arguments: ["src": icon],
            contentWorld: .page
        )
        guard decoded as? Bool == true else { return nil }
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let data = try? await webView.pdf(configuration: configuration),
              let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1)
        else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: size.width / box.width, y: -size.height / box.height)
            cg.translateBy(x: -box.minX, y: -box.minY)
            cg.drawPDFPage(page)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded?.resume()
        loaded = nil
    }
}
