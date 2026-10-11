import CryptoKit
import UIKit
import WebKit

/// Rasterizes server-published icons (SVG data URLs included, which UIKit
/// can't decode) through one off-screen web view, as vector PDF drawn into a
/// template image. Drawn icons are kept on disk, so later launches need no
/// web view.
@MainActor
final class MCPAppIconRenderer: NSObject, WKNavigationDelegate {
    static let shared = MCPAppIconRenderer()

    private let directory = URL.cachesDirectory.appending(path: "mcp-app-icons")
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

    /// The icon as drawn before, from memory or disk.
    func storedImage(for icon: String, side: CGFloat) -> UIImage? {
        let key = "\(side)|\(icon)"
        if let image = images[key] {
            return image
        }
        let scale = UIGraphicsImageRendererFormat.preferred().scale
        guard let data = try? Data(contentsOf: file(for: key)),
              let image = UIImage(data: data, scale: scale)?.withRenderingMode(.alwaysTemplate) else {
            return nil
        }
        images[key] = image
        return image
    }

    func image(for icon: String, side: CGFloat) async -> UIImage? {
        let key = "\(side)|\(icon)"
        if let image = storedImage(for: icon, side: side) {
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
            if let data = image?.pngData() {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file(for: key), options: .atomic)
            }
            return image
        }
        queue = Task { _ = await job.value }
        return await job.value
    }

    private func file(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).png")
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
