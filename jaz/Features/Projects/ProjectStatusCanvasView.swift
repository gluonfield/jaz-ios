import SwiftUI
import WebKit

/// Sandboxed Live Status Canvas rendered inside a non-persistent `WKWebView`
/// with strict `script-src 'none'` page CSP and zero-reload DOM updates driven
/// from the isolated `.defaultClient` content world whenever `canvas.revision`
/// or `canvas.html` changes.
struct ProjectStatusCanvasWebView: UIViewRepresentable {
    var html: String
    var revision: Int64
    var scrollEnabled = false
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onOpenLink: (URL) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, contentWorld: .defaultClient, name: Coordinator.handlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = scrollEnabled
        context.coordinator.webView = webView
        update(webView, context: context)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(webView, context: context)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.handlerName,
            contentWorld: .defaultClient
        )
    }

    private func update(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onHeightChange = onHeightChange
        coordinator.onOpenLink = onOpenLink
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.pinchGestureRecognizer?.isEnabled = scrollEnabled

        let scheme = context.environment.colorScheme
        if coordinator.loadedColorScheme != scheme {
            coordinator.loadShell(colorScheme: scheme)
        }
        coordinator.applyCanvas(html: html, revision: revision)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        static let handlerName = "jazStatusCanvas"
        private static let shellOrigin = URL(string: "https://status-canvas.local/")

        weak var webView: WKWebView?
        var onHeightChange: (CGFloat) -> Void = { _ in }
        var onOpenLink: (URL) -> Void = { _ in }

        private(set) var loadedColorScheme: ColorScheme?
        private(set) var shellLoadCount = 0
        private var shellReady = false
        private var allowInitialNavigation = false
        private var pendingUpdate: CanvasPayload?
        private var appliedUpdate: CanvasPayload?

        struct CanvasPayload: Equatable {
            var html: String
            var revision: Int64
        }

        func loadShell(colorScheme: ColorScheme) {
            loadedColorScheme = colorScheme
            shellLoadCount += 1
            shellReady = false
            appliedUpdate = nil
            allowInitialNavigation = true
            let shell = Self.shellHTML(colorScheme: colorScheme)
            webView?.loadHTMLString(shell, baseURL: Self.shellOrigin)
        }

        func applyCanvas(html: String, revision: Int64) {
            let next = CanvasPayload(html: html, revision: revision)
            pendingUpdate = next
            guard shellReady, appliedUpdate != next else {
                return
            }
            pushDOMUpdate(next)
        }

        private func pushDOMUpdate(_ payload: CanvasPayload) {
            guard let webView else { return }
            appliedUpdate = payload
            webView.callAsyncJavaScript(
                Self.domPatchScript,
                arguments: ["rawHTML": payload.html],
                in: nil,
                in: .defaultClient
            ) { _ in }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            shellReady = true
            webView.callAsyncJavaScript(
                Self.installObserverScript,
                arguments: [:],
                in: nil,
                in: .defaultClient
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let pending = self.pendingUpdate, self.appliedUpdate != pending else {
                        return
                    }
                    self.pushDOMUpdate(pending)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if allowInitialNavigation,
               navigationAction.navigationType == .other,
               navigationAction.targetFrame?.isMainFrame == true,
               let origin = Self.shellOrigin,
               navigationAction.request.url == origin {
                allowInitialNavigation = false
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else {
                return
            }
            switch type {
            case "height":
                if let height = (body["height"] as? NSNumber)?.doubleValue, height > 0 {
                    onHeightChange(CGFloat(height))
                }
            case "link":
                if let href = body["href"] as? String,
                   let url = URL(string: href.trimmed),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "https" || scheme == "http" {
                    onOpenLink(url)
                }
            default:
                break
            }
        }

        static func shellHTML(colorScheme: ColorScheme) -> String {
            let csp = "default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; frame-src 'none'; base-uri 'none'; form-action 'none'"
            return """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="\(csp)">
            <style id="jaz-canvas-theme">
            \(ArtifactDocumentBuilder.themeCSS(colorScheme: colorScheme))
            *{box-sizing:border-box}
            html,body{margin:0;padding:0;background:transparent;color:var(--color-ink);font-family:var(--font-sans);font-size:14px;line-height:1.5;-webkit-font-smoothing:antialiased}
            #jaz-status-canvas-root{padding:12px;width:100%;overflow-wrap:anywhere}
            #jaz-status-canvas-root img,#jaz-status-canvas-root svg{max-width:100%;height:auto}
            #jaz-status-canvas-root table{width:100%;border-collapse:collapse}
            #jaz-status-canvas-root a{color:var(--color-primary)}
            </style>
            <style id="jaz-canvas-author-style"></style>
            </head>
            <body>
            <div id="jaz-status-canvas-root"></div>
            </body>
            </html>
            """
        }

        private static let installObserverScript = """
        const root = document.getElementById('jaz-status-canvas-root');
        const post = (payload) => {
          try { window.webkit?.messageHandlers?.jazStatusCanvas?.postMessage(payload); } catch (_) {}
        };
        const measure = () => {
          const height = Math.max(root?.scrollHeight || 0, document.body?.scrollHeight || 0, document.documentElement.offsetHeight || 0);
          if (height > 0) post({ type: 'height', height });
        };
        if (!window.__jazCanvasInitialized) {
          window.__jazCanvasInitialized = true;
          window.__jazMeasureCanvas = measure;
          if ('ResizeObserver' in window && root) {
            const observer = new ResizeObserver(measure);
            observer.observe(root);
            observer.observe(document.documentElement);
          }
          document.addEventListener('click', (event) => {
            const link = event.target?.closest?.('a[href]');
            if (!link) return;
            event.preventDefault();
            post({ type: 'link', href: String(link.getAttribute('href') || '') });
          });
        }
        measure();
        """

        private static let domPatchScript = """
        const root = document.getElementById('jaz-status-canvas-root');
        const styleEl = document.getElementById('jaz-canvas-author-style');
        if (!root || !styleEl) return;
        const parser = new DOMParser();
        const text = String(rawHTML || '');
        const trimmed = text.trimStart().toLowerCase();
        const isFullDoc = trimmed.startsWith('<!doctype') || trimmed.startsWith('<html');
        const parsed = parser.parseFromString(isFullDoc ? text : '<!doctype html><html><body>' + text + '</body></html>', 'text/html');
        parsed.querySelectorAll('script, iframe, object, embed, meta, base, link').forEach((node) => node.remove());
        const styles = [];
        parsed.querySelectorAll('style').forEach((node) => {
          styles.push(node.textContent || '');
          node.remove();
        });
        parsed.querySelectorAll('*').forEach((el) => {
          for (const attr of Array.from(el.attributes)) {
            const name = attr.name.toLowerCase();
            if (name.startsWith('on')) {
              el.removeAttribute(attr.name);
            } else if ((name === 'href' || name === 'src') && attr.value.trim().toLowerCase().startsWith('javascript:')) {
              el.removeAttribute(attr.name);
            }
          }
        });
        styleEl.textContent = styles.join('\\n');
        const fragment = document.createDocumentFragment();
        while (parsed.body && parsed.body.firstChild) {
          fragment.appendChild(document.adoptNode(parsed.body.firstChild));
        }
        root.replaceChildren(fragment);
        requestAnimationFrame(() => {
          window.__jazMeasureCanvas?.();
        });
        """
    }
}

/// Native card hosting the Live Status Canvas with title, revision, summary,
/// live indicator, and an expandable full-screen sheet.
struct ProjectStatusCanvasCard: View {
    @Environment(\.openURL) private var openURL

    let canvas: ProjectStatusCanvas
    let isLive: Bool

    @State private var measuredHeight: CGFloat = 180
    @State private var showExpanded = false

    private var clampedHeight: CGFloat {
        min(max(measuredHeight, 120), 440)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(
                    canvas.title.trimmed.isEmpty ? "Status Canvas" : canvas.title.trimmed,
                    systemImage: "rectangle.3.group"
                )
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)

                if isLive {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(JazTheme.primary)
                            .frame(width: 6, height: 6)
                        Text("Live")
                            .font(JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(JazTheme.primary.opacity(0.12)))
                }

                Spacer(minLength: 4)

                if canvas.revision > 0 {
                    Text("r\(canvas.revision)")
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                }

                Button {
                    showExpanded = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel("Expand status canvas")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, canvas.summary.trimmed.isEmpty ? 8 : 4)

            if !canvas.summary.trimmed.isEmpty {
                Text(canvas.summary.trimmed)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink2)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            Divider()
                .overlay(JazTheme.border)

            ProjectStatusCanvasWebView(
                html: canvas.html,
                revision: canvas.revision,
                scrollEnabled: measuredHeight > 440,
                onHeightChange: { nextHeight in
                    if abs(nextHeight - measuredHeight) > 2 {
                        measuredHeight = nextHeight
                    }
                },
                onOpenLink: { url in
                    openURL(url)
                }
            )
            .frame(height: clampedHeight)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .sheet(isPresented: $showExpanded) {
            NavigationStack {
                ProjectStatusCanvasWebView(
                    html: canvas.html,
                    revision: canvas.revision,
                    scrollEnabled: true,
                    onOpenLink: { url in
                        openURL(url)
                    }
                )
                .background(JazTheme.bg.ignoresSafeArea())
                .navigationTitle(canvas.title.trimmed.isEmpty ? "Status Canvas" : canvas.title.trimmed)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showExpanded = false }
                    }
                }
            }
        }
    }
}
