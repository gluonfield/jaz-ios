import UIKit
import WebKit

/// Draws an image the web can load (SVG included, which UIKit can't decode)
/// through one off-screen web view, as PDF drawn into a bitmap. The image
/// sits in an `<img>`, where an SVG runs no script and loads nothing else.
@MainActor
final class WebImageRasterizer: NSObject, WKNavigationDelegate {
    static let shared = WebImageRasterizer()

    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>html,body{margin:0;background:transparent}img{display:block}</style>
    </head><body><img alt="" referrerpolicy="no-referrer"></body></html>
    """

    private var queue: (token: UUID, task: Task<Void, Never>)?
    private var pageLoaded = false
    private var loaded: CheckedContinuation<Bool, Never>?
    private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.navigationDelegate = self
        return view
    }()

    /// The image at `source`, a `data:` or `https:` URL, drawn `size` points
    /// large at `scale` pixels a point. `size` is handed the image's own size.
    func image(source: String, scale: CGFloat, size: @escaping (CGSize) -> CGSize) async -> UIImage? {
        let previous = queue?.task
        let token = UUID()
        let job = Task { () -> UIImage? in
            await previous?.value
            return await draw(source, scale: scale, size: size)
        }
        let tail = Task { [weak self] in
            _ = await job.value
            if self?.queue?.token == token {
                self?.queue = nil
            }
        }
        queue = (token, tail)
        return await job.value
    }

    private func draw(_ source: String, scale: CGFloat, size: (CGSize) -> CGSize) async -> UIImage? {
        if !pageLoaded {
            let ready = await withCheckedContinuation { continuation in
                loaded = continuation
                webView.loadHTMLString(Self.page, baseURL: nil)
            }
            guard ready else { return nil }
            pageLoaded = true
        }
        // Images are drawn one at a time, so one that never arrives gives up
        // its turn rather than holding every image behind it.
        let measured: Any?
        do {
            measured = try await webView.callAsyncJavaScript(
                "const img = document.querySelector('img')\nif (!img) return 'missing'\nimg.removeAttribute('style')\nimg.removeAttribute('src')\nimg.src = src\nawait Promise.race([img.decode(), new Promise((_, reject) => setTimeout(reject, patience))])\nreturn [img.naturalWidth, img.naturalHeight]",
                arguments: ["src": source, "patience": 15_000],
                contentWorld: .page
            )
        } catch {
            if (error as NSError).domain == WKError.errorDomain,
               [WKError.webContentProcessTerminated.rawValue, WKError.webViewInvalidated.rawValue].contains((error as NSError).code) {
                pageLoaded = false
            }
            return nil
        }
        if (measured as? String) == "missing" {
            pageLoaded = false
            return nil
        }
        guard let natural = measured as? [NSNumber],
              natural.count == 2,
              natural[0].doubleValue > 0,
              natural[1].doubleValue > 0
        else { return nil }
        let target = size(CGSize(width: natural[0].doubleValue, height: natural[1].doubleValue))
        guard target.width >= 1, target.height >= 1 else { return nil }
        webView.frame = CGRect(origin: .zero, size: target)
        _ = try? await webView.callAsyncJavaScript(
            "const img = document.querySelector('img')\nimg.style.width = width + 'px'\nimg.style.height = height + 'px'",
            arguments: ["width": target.width, "height": target.height],
            contentWorld: .page
        )
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(origin: .zero, size: target)
        guard let data = try? await webView.pdf(configuration: configuration) else { return nil }
        return Self.bitmap(pdf: data, size: target, scale: scale)
    }

    /// The first page of a web view's PDF, drawn `size` points large.
    static func bitmap(pdf data: Data, size: CGSize, scale: CGFloat) -> UIImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1)
        else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: size.width / box.width, y: -size.height / box.height)
            cg.translateBy(x: -box.minX, y: -box.minY)
            cg.drawPDFPage(page)
        }
    }

    private func finishLoading(succeeded: Bool) {
        loaded?.resume(returning: succeeded)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(succeeded: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading(succeeded: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoading(succeeded: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page went with the process; wake any waiter and reload next time.
        pageLoaded = false
        finishLoading(succeeded: false)
    }
}
