import Foundation
import SwiftUI

enum ArtifactDocumentBuilder {
    private static let csp =
        "default-src 'none'; script-src 'unsafe-inline' https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com; style-src 'unsafe-inline' https://fonts.googleapis.com https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; font-src data: https://fonts.gstatic.com https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; img-src data: blob: https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com https://fonts.gstatic.com https://fonts.googleapis.com; connect-src https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com; media-src data: blob: https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; frame-src 'none'; base-uri 'none'; form-action 'none'"

    private static let resizeObserverLayoutWarning =
        "ResizeObserver loop completed with undelivered notifications."

    static func errorForDisplay(_ message: String) -> String? {
        message == resizeObserverLayoutWarning ? nil : message
    }

    // Desktop's bridge (`lib/artifacts.ts`), posting to the app where desktop
    // posts to its parent frame. Picked files are read before they cross: a
    // script message carries text, not `File` objects.
    private static let bridgeScript = """
    (() => {
      const post = (message) => {
        try {
          window.webkit?.messageHandlers?.jazArtifact?.postMessage(message);
        } catch (_) {}
      };
      const measure = () => {
        const height = Math.max(document.body?.scrollHeight || 0, document.documentElement.offsetHeight || 0);
        if (height > 0) post({ type: 'jaz:artifact-height', height });
      };
      const read = (file) => new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve({ name: String(file.name || 'file'), type: String(file.type || ''), data: String(reader.result).split(',')[1] || '' });
        reader.onerror = () => reject(new Error('Could not read ' + (file.name || 'the file')));
        reader.readAsDataURL(file);
      });
      window.sendPrompt = (text, files) => {
        const picked = Array.from(files || []).filter((file) => file instanceof Blob);
        Promise.all(picked.map(read)).then(
          (files) => post({ type: 'jaz:artifact-send-prompt', text: String(text || ''), files }),
          (error) => post({ type: 'jaz:artifact-error', message: String(error.message) })
        );
      };
      window.openLink = (href) => post({ type: 'jaz:artifact-link', href: String(href || '') });
      window.openView = (name, title) => post({ type: 'jaz:artifact-open-view', name: String(name || ''), title: String(title || '') });
      window.addEventListener('error', (event) => post({ type: 'jaz:artifact-error', message: String(event.message || 'Artifact script error') }));
      window.addEventListener('unhandledrejection', (event) => post({ type: 'jaz:artifact-error', message: String(event.reason?.message || event.reason || 'Artifact promise rejection') }));
      document.addEventListener('click', (event) => {
        const link = event.target?.closest?.('a[href]');
        if (!link) return;
        event.preventDefault();
        window.openLink(link.getAttribute('href'));
      });
      const observer = 'ResizeObserver' in window ? new ResizeObserver(measure) : null;
      if (observer) observer.observe(document.documentElement);
      const observeBody = () => {
        if (observer && document.body) observer.observe(document.body);
        measure();
      };
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', observeBody, { once: true });
      } else {
        observeBody();
      }
      window.addEventListener('load', measure);
      window.addEventListener('resize', measure);
      requestAnimationFrame(measure);
    })();
    """

    // A view draws `data` and hears of later changes, and of changes in what
    // the thread's agent is doing. The app posts both to the page itself.
    private static func dataScript(_ state: ArtifactLiveState) -> String {
        guard let data = state.data else { return "" }
        return """
        (() => {
          const listeners = new Set();
          const watchers = new Set();
          window.data = \(inlineJSON(data));
          window.agentState = '\(state.agentState.rawValue)';
          window.onAgentState = (listener) => {
            watchers.add(listener);
            return () => watchers.delete(listener);
          };
          window.saveData = (value) => { window.data = value; };
          window.onData = (listener) => {
            listeners.add(listener);
            return () => listeners.delete(listener);
          };
          window.addEventListener('message', (event) => {
            if (event.source !== window) return;
            if (event.data?.type === 'jaz:canvas-data') {
              window.data = event.data.data;
              listeners.forEach((listener) => listener(window.data));
            }
            if (event.data?.type === 'jaz:artifact-agent-state' && event.data.state !== window.agentState) {
              window.agentState = event.data.state;
              watchers.forEach((listener) => listener(window.agentState));
            }
          });
        })();
        """
    }

    // A view in a thread keeps one JSON value of its own, which is there
    // again when the view next opens.
    private static func viewStateScript(_ state: String?) -> String {
        guard let state else { return "" }
        return """
        window.viewState = \(inlineJSON(state));
        window.setViewState = (value) => {
          window.viewState = value;
          window.webkit?.messageHandlers?.jazArtifact?.postMessage({ type: 'jaz:artifact-view-state', state: JSON.stringify(value ?? null) });
        };
        """
    }

    /// JSON text made safe inside a script element.
    static func inlineJSON(_ json: String) -> String {
        json
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    // jaz's `protocol/artifacthost` styles, which
    // `scripts/generate_protocol_dtos.py` copies: the tokens reach every
    // document, the widget styles only a widget.
    private static let tokensCSS = hostCSS("tokens")
    private static let widgetCSS = hostCSS("widget")

    private static func hostCSS(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "css").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    static func isRenderable(_ artifact: ArtifactEvent) -> Bool {
        !artifact.title.trimmed.isEmpty && !artifact.widgetCode.trimmed.isEmpty
    }

    /// The page for a widget, an artifact or a plugin's view. `built` is what
    /// the page starts with; `viewState` is nil for a page that cannot save
    /// any; `hostScript` is what else its host gives it, such as `window.jaz`.
    static func document(
        for code: String,
        colorScheme: ColorScheme,
        built: ArtifactLiveState = ArtifactLiveState(),
        viewState: String? = nil,
        hostScript: String = ""
    ) -> String {
        let bridge = bridgeScript + dataScript(built) + viewStateScript(viewState) + hostScript
        let tokens = themeCSS(colorScheme: colorScheme) + tokensCSS
        if isFullHTMLDocument(code) {
            return injectSupport(supportMarkup(css: tokens, bridge: bridge), into: code)
        }
        return """
        <!doctype html><html><head><meta charset="utf-8">\(supportMarkup(css: tokens + widgetCSS, bridge: bridge))</head><body>\(code)</body></html>
        """
    }

    private static func supportMarkup(css: String, bridge: String) -> String {
        let viewportMeta = #"<meta name="viewport" content="width=device-width, initial-scale=1">"#
        let cspMeta = #"<meta http-equiv="Content-Security-Policy" content="\#(htmlAttributeEscape(csp))">"#
        return "\(viewportMeta)\(cspMeta)<style>\(css)</style><script>\(bridge)</script>"
    }

    /// A whole document frames itself; a fragment is framed by its host.
    static func isFullHTMLDocument(_ code: String) -> Bool {
        let head = code.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64).lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html")
    }

    private static let headPrefixPattern =
        #"^\s*(?:<!doctype\s[^>]*>\s*)?(?:<html(?:\s[^>]*)?>\s*)?<head(?:\s[^>]*)?>"#
    private static let docPrefixPattern =
        #"^\s*(?:<!doctype\s[^>]*>\s*)?(?:<html(?:\s[^>]*)?>\s*)?"#

    /// Injects host CSP, viewport, theme, and bridge strictly at the start of `<head>`
    /// (anchored to the document prefix, matching desktop `artifacts.ts`), so author comments
    /// or early scripts can never push the host CSP meta into a comment or after untrusted code.
    private static func injectSupport(_ support: String, into code: String) -> String {
        if let head = code.range(of: headPrefixPattern, options: [.regularExpression, .caseInsensitive]) {
            return String(code[..<head.upperBound]) + support + String(code[head.upperBound...])
        }
        if let prefix = code.range(of: docPrefixPattern, options: [.regularExpression, .caseInsensitive]) {
            return String(code[..<prefix.upperBound]) + "<head>\(support)</head>" + String(code[prefix.upperBound...])
        }
        return "<head>\(support)</head>" + code
    }

    /// The Jaz colours and fonts as the CSS variables a hosted page reads.
    static func themeCSS(colorScheme: ColorScheme) -> String {
        let dark = colorScheme == .dark
        let values = dark ? darkValues : lightValues
        let vars = values.map { "\($0.key):\($0.value);" }.joined()
        return ":root{color-scheme:\(dark ? "dark" : "light");\(vars)\(rampVars(dark: dark))}"
    }

    private static let lightValues: [String: String] = [
        "--color-bg": "oklch(0.963 0.007 262)",
        "--color-surface": "oklch(0.94 0.009 262)",
        "--color-surface-2": "oklch(0.906 0.011 262)",
        "--color-ink": "oklch(0.27 0.01 262)",
        "--color-ink-2": "oklch(0.5 0.01 262)",
        "--color-ink-3": "oklch(0.57 0.01 262)",
        "--color-primary": "oklch(0.5 0.13 262)",
        "--color-primary-strong": "oklch(0.43 0.13 262)",
        "--color-primary-soft": "oklch(0.92 0.035 262)",
        "--color-on-primary": "oklch(1 0 0)",
        "--color-border": "oklch(0.853 0.01 262)",
        "--color-danger": "oklch(0.55 0.17 25)",
        "--color-danger-soft": "oklch(0.94 0.035 25)",
        "--font-sans": "ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, sans-serif",
        "--font-mono": "ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace",
        "--radius-control": "10px",
        "--radius-card": "12px"
    ]

    private static let darkValues: [String: String] = [
        "--color-bg": "oklch(0.208 0.007 262)",
        "--color-surface": "oklch(0.248 0.009 262)",
        "--color-surface-2": "oklch(0.298 0.011 262)",
        "--color-ink": "oklch(0.945 0.01 262)",
        "--color-ink-2": "oklch(0.76 0.01 262)",
        "--color-ink-3": "oklch(0.62 0.01 262)",
        "--color-primary": "oklch(0.79 0.13 262)",
        "--color-primary-strong": "oklch(0.85 0.13 262)",
        "--color-primary-soft": "oklch(0.35 0.05 262)",
        "--color-on-primary": "oklch(0.2 0.03 262)",
        "--color-border": "oklch(0.325 0.01 262)",
        "--color-danger": "oklch(0.68 0.19 25)",
        "--color-danger-soft": "oklch(0.32 0.07 25)",
        "--font-sans": "ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, sans-serif",
        "--font-mono": "ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace",
        "--radius-control": "10px",
        "--radius-card": "12px"
    ]

    private static func rampVars(dark: Bool) -> String {
        ramps.map { name, ramp in
            dark
                ? "--artifact-\(name)-fill:\(ramp.darkFill);--artifact-\(name)-stroke:\(ramp.darkStroke);--artifact-\(name)-text:\(ramp.fill);"
                : "--artifact-\(name)-fill:\(ramp.fill);--artifact-\(name)-stroke:\(ramp.stroke);--artifact-\(name)-text:\(ramp.text);"
        }
        .joined()
    }

    private static let ramps: [String: (fill: String, stroke: String, text: String, darkFill: String, darkStroke: String)] = [
        "purple": ("#EEEDFE", "#534AB7", "#26215C", "#3C3489", "#CECBF6"),
        "teal": ("#E1F5EE", "#0F6E56", "#04342C", "#085041", "#9FE1CB"),
        "coral": ("#FAECE7", "#993C1D", "#4A1B0C", "#712B13", "#F5C4B3"),
        "pink": ("#FBEAF0", "#993556", "#4B1528", "#72243E", "#F4C0D1"),
        "gray": ("#F1EFE8", "#5F5E5A", "#2C2C2A", "#444441", "#D3D1C7"),
        "blue": ("#E6F1FB", "#185FA5", "#042C53", "#0C447C", "#B5D4F4"),
        "green": ("#EAF3DE", "#3B6D11", "#173404", "#27500A", "#C0DD97"),
        "amber": ("#FAEEDA", "#854F0B", "#412402", "#633806", "#FAC775"),
        "red": ("#FCEBEB", "#A32D2D", "#501313", "#791F1F", "#F7C1C1")
    ]

    private static func htmlAttributeEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
