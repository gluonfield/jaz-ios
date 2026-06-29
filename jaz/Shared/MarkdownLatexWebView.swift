import Foundation
import SwiftUI
import WebKit

private let markdownLatexHandler = "jazMarkdownLatex"

func clampLatexHeight(_ height: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
    guard height.isFinite else { return minimum }
    return min(maximum, max(minimum, height.rounded(.up)))
}

struct MarkdownLatexWebView: UIViewRepresentable {
    var document: String
    var scrollEnabled = false
    var onOpenURL: (URL) -> Void = { _ in }
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onOpenURL: onOpenURL,
            onHeightChange: onHeightChange,
            onError: onError
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: markdownLatexHandler)

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = scrollEnabled
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: URL(string: "https://markdown-latex.local/"))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        context.coordinator.onHeightChange = onHeightChange
        context.coordinator.onError = onError
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.showsHorizontalScrollIndicator = scrollEnabled
        if context.coordinator.loadedDocument != document {
            context.coordinator.loadedDocument = document
            webView.loadHTMLString(document, baseURL: URL(string: "https://markdown-latex.local/"))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: markdownLatexHandler)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onOpenURL: (URL) -> Void
        var onHeightChange: (CGFloat) -> Void
        var onError: (String) -> Void
        var loadedDocument = ""

        init(
            onOpenURL: @escaping (URL) -> Void,
            onHeightChange: @escaping (CGFloat) -> Void,
            onError: @escaping (String) -> Void
        ) {
            self.onOpenURL = onOpenURL
            self.onHeightChange = onHeightChange
            self.onError = onError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "jaz:latex-height":
                if let height = Self.cgFloat(body["height"]) {
                    onHeightChange(height)
                }
            case "jaz:latex-error":
                onError((body["message"] as? String)?.trimmed ?? "Could not render LaTeX.")
            case "jaz:latex-link":
                guard let href = body["href"] as? String,
                      let url = URL(string: href)
                else { return }
                onOpenURL(url)
            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                onOpenURL(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onError(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onError(error.localizedDescription)
        }

        private static func cgFloat(_ value: Any?) -> CGFloat? {
            if let value = value as? CGFloat { return value }
            if let value = value as? Double { return CGFloat(value) }
            if let value = value as? Int { return CGFloat(value) }
            if let value = value as? NSNumber { return CGFloat(truncating: value) }
            return nil
        }
    }
}

enum MarkdownLatexDocument {
    static func displayMath(expression: String, colorScheme: ColorScheme) -> String {
        document(
            mode: "display",
            source: expression,
            fontSize: 15 * JazFont.scale,
            fontWeight: 400,
            textAlign: "left",
            colorScheme: colorScheme
        )
    }

    static func markdownProse(
        source: String,
        fontSize: CGFloat,
        fontWeight: Int,
        textAlignment: TextAlignment,
        colorScheme: ColorScheme
    ) -> String {
        document(
            mode: "markdown",
            source: source,
            fontSize: fontSize * JazFont.scale,
            fontWeight: fontWeight,
            textAlign: cssTextAlign(textAlignment),
            colorScheme: colorScheme
        )
    }

    private static func document(
        mode: String,
        source: String,
        fontSize: CGFloat,
        fontWeight: Int,
        textAlign: String,
        colorScheme: ColorScheme
    ) -> String {
        """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
          <meta http-equiv="Content-Security-Policy" content="\(htmlAttributeEscape(csp))">
          <style>\(themeCSS(colorScheme: colorScheme))\(baseCSS(fontSize: fontSize, fontWeight: fontWeight, textAlign: textAlign))</style>
          <script>
            window.MathJax = {
              tex: {
                inlineMath: [['\\\\(', '\\\\)']],
                displayMath: [['\\\\[', '\\\\]'], ['$$', '$$']],
                processEscapes: true
              },
              chtml: {
                matchFontHeight: false,
                mtextInheritFont: true
              },
              startup: { typeset: false }
            };
          </script>
          <script defer src="https://cdn.jsdelivr.net/npm/marked@12.0.2/marked.min.js"></script>
          <script defer src="https://cdn.jsdelivr.net/npm/mathjax@3/es5/tex-chtml.js"></script>
          <script>\(bridgeScript)</script>
        </head>
        <body>
          <main id="content"></main>
          <script>
            window.addEventListener('load', () => window.jazRenderLatex(\(jsStringLiteral(mode)), \(jsStringLiteral(source))));
          </script>
        </body>
        </html>
        """
    }

    private static let csp =
        "default-src 'none'; script-src 'unsafe-inline' https://cdn.jsdelivr.net; style-src 'unsafe-inline'; font-src data: https://cdn.jsdelivr.net; connect-src https://cdn.jsdelivr.net; img-src data:; base-uri 'none'; form-action 'none'"

    private static let bridgeScript = #"""
    (() => {
      const post = (message) => {
        try {
          window.webkit?.messageHandlers?.jazMarkdownLatex?.postMessage(message);
        } catch (_) {}
      };
      const measure = () => {
        const body = document.body;
        const root = document.documentElement;
        post({
          type: 'jaz:latex-height',
          height: Math.max(body?.scrollHeight || 0, body?.offsetHeight || 0, root?.scrollHeight || 0)
        });
      };
      const escapeHTML = (value) => String(value || '')
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
      const protectMath = (source) => {
        const math = [];
        const text = String(source || '').replace(/\\\(([\s\S]*?)\\\)/g, (match) => {
          const token = `JAZMATH${math.length}TOKEN`;
          math.push(match);
          return token;
        });
        return { text, math };
      };
      const restoreMath = (html, math) => {
        let out = html;
        math.forEach((value, index) => {
          out = out.split(`JAZMATH${index}TOKEN`).join(escapeHTML(value));
        });
        return out;
      };
      const markdownHTML = (source) => {
        const protectedSource = protectMath(source);
        const parsed = window.marked?.parse
          ? window.marked.parse(protectedSource.text, { gfm: true, breaks: true, mangle: false, headerIds: false })
          : escapeHTML(protectedSource.text).replace(/\n/g, '<br>');
        return restoreMath(parsed, protectedSource.math);
      };
      const typeset = (content) => {
        if (!window.MathJax?.typesetPromise) {
          post({ type: 'jaz:latex-error', message: 'MathJax did not load.' });
          measure();
          return;
        }
        window.MathJax.typesetPromise([content])
          .then(() => requestAnimationFrame(measure))
          .catch((error) => {
            post({ type: 'jaz:latex-error', message: String(error?.message || error || 'Could not render LaTeX.') });
            measure();
          });
      };
      window.jazRenderLatex = (mode, source) => {
        const content = document.getElementById('content');
        if (!content) return;
        if (mode === 'display') {
          content.className = 'display';
          content.textContent = `\\[${String(source || '')}\\]`;
        } else {
          content.className = 'markdown';
          content.innerHTML = markdownHTML(source);
        }
        typeset(content);
      };
      document.addEventListener('click', (event) => {
        const link = event.target?.closest?.('a[href]');
        if (!link) return;
        event.preventDefault();
        post({ type: 'jaz:latex-link', href: String(link.href || '') });
      });
      window.addEventListener('error', (event) => {
        if (String(event.message || '').trim()) {
          post({ type: 'jaz:latex-error', message: String(event.message) });
        }
      });
      window.addEventListener('unhandledrejection', (event) => {
        post({ type: 'jaz:latex-error', message: String(event.reason?.message || event.reason || 'Could not render LaTeX.') });
      });
      if ('ResizeObserver' in window) new ResizeObserver(measure).observe(document.documentElement);
      requestAnimationFrame(measure);
    })();
    """#

    private static func baseCSS(fontSize: CGFloat, fontWeight: Int, textAlign: String) -> String {
        """
        *{box-sizing:border-box}html{background:transparent;color:var(--color-ink);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",sans-serif;font-size:\(rounded(fontSize))px}body{margin:0;background:transparent;color:var(--color-ink);font: \(fontWeight) \(rounded(fontSize))px -apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",sans-serif;line-height:1.45;-webkit-font-smoothing:antialiased;overflow:hidden;text-align:\(textAlign)}#content{margin:0;padding:0;min-height:1px}#content.markdown>*:first-child{margin-top:0}#content.markdown>*:last-child{margin-bottom:0}p{margin:0 0 .65em}strong{font-weight:650}em{font-style:italic}a{color:var(--color-primary-strong);text-decoration:underline;text-underline-offset:2px}code{font-family:"SF Mono",ui-monospace,Menlo,monospace;font-size:.92em;background:var(--color-surface-2);border-radius:4px;padding:.08em .25em}mjx-container{color:var(--color-ink);outline:0}mjx-container[jax="CHTML"][display="true"]{margin:0!important;padding:2px 0;overflow-x:auto;overflow-y:hidden;max-width:100%}mjx-container[jax="CHTML"]:not([display="true"]){display:inline-block;vertical-align:-.2em}.display{min-width:100%}
        """
    }

    private static func themeCSS(colorScheme: ColorScheme) -> String {
        let dark = colorScheme == .dark
        return dark
            ? ":root{color-scheme:dark;--color-ink:oklch(0.945 0.004 262);--color-ink-2:oklch(0.76 0.006 262);--color-surface-2:oklch(0.298 0.009 262);--color-primary-strong:oklch(0.85 0.11 262)}"
            : ":root{color-scheme:light;--color-ink:oklch(0.27 0.01 262);--color-ink-2:oklch(0.5 0.01 262);--color-surface-2:oklch(0.906 0.011 262);--color-primary-strong:oklch(0.43 0.13 262)}"
    }

    private static func cssTextAlign(_ alignment: TextAlignment) -> String {
        switch alignment {
        case .center: return "center"
        case .trailing: return "right"
        default: return "left"
        }
    }

    private static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let encoded = String(data: data, encoding: .utf8)
        else { return "\"\"" }
        return encoded
    }

    private static func htmlAttributeEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func rounded(_ value: CGFloat) -> String {
        String(format: "%.2f", Double(value))
    }
}
