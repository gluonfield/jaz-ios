import Foundation
import SwiftUI

enum ArtifactDocumentBuilder {
    private static let csp =
        "default-src 'none'; script-src 'unsafe-inline' https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com; style-src 'unsafe-inline' https://fonts.googleapis.com https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; font-src data: https://fonts.gstatic.com https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; img-src data: blob: https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com https://fonts.gstatic.com https://fonts.googleapis.com; connect-src https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com; media-src data: blob: https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com; frame-src 'none'; base-uri 'none'; form-action 'none'"

    private static let bridgeScript = """
    (() => {
      const post = (message) => {
        try {
          window.webkit?.messageHandlers?.jazArtifact?.postMessage(message);
        } catch (_) {}
      };
      const measure = () => post({ type: 'jaz:artifact-height', height: Math.max(document.body?.scrollHeight || 0, document.documentElement.scrollHeight || 0) });
      window.sendPrompt = (text) => post({ type: 'jaz:artifact-send-prompt', text: String(text || '') });
      window.openLink = (href) => post({ type: 'jaz:artifact-link', href: String(href || '') });
      window.addEventListener('error', (event) => post({ type: 'jaz:artifact-error', message: String(event.message || 'Artifact script error') }));
      window.addEventListener('unhandledrejection', (event) => post({ type: 'jaz:artifact-error', message: String(event.reason?.message || event.reason || 'Artifact promise rejection') }));
      document.addEventListener('click', (event) => {
        const link = event.target?.closest?.('a[href]');
        if (!link) return;
        event.preventDefault();
        window.openLink(link.href);
      });
      if ('ResizeObserver' in window) new ResizeObserver(measure).observe(document.documentElement);
      window.addEventListener('load', measure);
      requestAnimationFrame(measure);
    })();
    """

    static func isRenderable(_ artifact: ArtifactEvent) -> Bool {
        !artifact.title.trimmed.isEmpty && !artifact.widgetCode.trimmed.isEmpty
    }

    static func document(for artifact: ArtifactEvent, colorScheme: ColorScheme) -> String {
        let code = artifact.widgetCode
        let support = supportMarkup(colorScheme: colorScheme, includeCSP: !hasContentSecurityPolicy(code))
        if isFullHTMLDocument(code) {
            return injectSupport(support, into: code)
        }
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(htmlAttributeEscape(csp))"><style>\(artifactCSS(colorScheme: colorScheme))</style><script>\(bridgeScript)</script></head><body>\(code)</body></html>
        """
    }

    private static func supportMarkup(colorScheme: ColorScheme, includeCSP: Bool) -> String {
        let cspMeta = includeCSP
            ? #"<meta http-equiv="Content-Security-Policy" content="\#(htmlAttributeEscape(csp))">"#
            : ""
        return "\(cspMeta)<style>\(themeCSS(colorScheme: colorScheme))</style><script>\(bridgeScript)</script>"
    }

    private static func isFullHTMLDocument(_ code: String) -> Bool {
        let head = code.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64).lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html")
    }

    private static func hasContentSecurityPolicy(_ code: String) -> Bool {
        code.range(of: "content-security-policy", options: [.caseInsensitive]) != nil
    }

    private static func injectSupport(_ support: String, into code: String) -> String {
        if let headOpen = code.range(of: #"<head(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]),
           let end = code[headOpen.lowerBound...].firstIndex(of: ">") {
            return String(code[..<code.index(after: end)]) + support + String(code[code.index(after: end)...])
        }
        if let headClose = code.range(of: #"</head\s*>"#, options: [.regularExpression, .caseInsensitive]) {
            return String(code[..<headClose.lowerBound]) + support + String(code[headClose.lowerBound...])
        }
        if let bodyOpen = code.range(of: #"<body(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]),
           let end = code[bodyOpen.lowerBound...].firstIndex(of: ">") {
            return String(code[..<code.index(after: end)]) + support + String(code[code.index(after: end)...])
        }
        return support + code
    }

    private static func artifactCSS(colorScheme: ColorScheme) -> String {
        """
        \(themeCSS(colorScheme: colorScheme))
        *{box-sizing:border-box}html{background:transparent;color:var(--color-ink);font-family:var(--font-sans);font-size:16px}body{margin:0;background:transparent;color:var(--color-ink);font-family:var(--font-sans);line-height:1.55;-webkit-font-smoothing:antialiased}button,input,select,textarea{font:inherit}button{min-height:40px;border-radius:var(--border-radius-md);border:.5px solid var(--color-border-secondary);background:transparent;color:var(--color-ink);padding:0 14px;cursor:pointer}button:hover{background:var(--color-surface-2)}a{color:var(--color-primary)}.sr-only{position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap;border:0}svg{display:block;max-width:100%;height:auto}.t{font:400 14px var(--font-sans);fill:var(--color-ink)}.ts{font:400 12px var(--font-sans);fill:var(--color-ink-2)}.th{font:500 14px var(--font-sans);fill:var(--color-ink)}.box{fill:var(--color-surface);stroke:var(--color-border)}.arr{fill:none;stroke:var(--color-ink-3);stroke-width:1.5}.leader{fill:none;stroke:var(--color-border);stroke-width:.5;stroke-dasharray:3 3}.node{cursor:pointer}.node:hover{opacity:.86}\(rampCSS)
        """
    }

    private static func themeCSS(colorScheme: ColorScheme) -> String {
        let dark = colorScheme == .dark
        let values = dark ? darkValues : lightValues
        let vars = values.map { "\($0.key):\($0.value);" }.joined()
        let aliases = [
            "--color-background-primary:var(--color-bg);",
            "--color-background-secondary:var(--color-surface);",
            "--color-background-tertiary:var(--color-surface-2);",
            "--color-background-info:var(--color-primary-soft);",
            "--color-background-danger:var(--color-danger-soft);",
            "--color-text-primary:var(--color-ink);",
            "--color-text-secondary:var(--color-ink-2);",
            "--color-text-tertiary:var(--color-ink-3);",
            "--color-text-info:var(--color-primary-strong);",
            "--color-text-danger:var(--color-danger);",
            "--color-border-tertiary:var(--color-border);",
            "--color-border-secondary:color-mix(in oklab,var(--color-border),var(--color-ink) 18%);",
            "--color-border-primary:color-mix(in oklab,var(--color-border),var(--color-ink) 30%);",
            "--color-border-info:var(--color-primary);",
            "--color-border-danger:var(--color-danger);",
            "--font-serif:Georgia,serif;",
            "--border-radius-md:var(--radius-control);",
            "--border-radius-lg:var(--radius-card);"
        ].joined()
        return ":root{color-scheme:\(dark ? "dark" : "light");\(vars)\(aliases)\(rampVars(dark: dark))}"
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
        "--color-border": "oklch(0.325 0.01 262)",
        "--color-danger": "oklch(0.68 0.19 25)",
        "--color-danger-soft": "oklch(0.32 0.07 25)",
        "--font-sans": "ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, sans-serif",
        "--font-mono": "ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace",
        "--radius-control": "10px",
        "--radius-card": "12px"
    ]

    private static let rampCSS = rampNames.map {
        ".c-\($0)>rect,.c-\($0)>circle,.c-\($0)>ellipse,.c-\($0)>polygon{fill:var(--artifact-\($0)-fill);stroke:var(--artifact-\($0)-stroke)}.c-\($0)>text,.c-\($0) .t,.c-\($0) .ts,.c-\($0) .th{fill:var(--artifact-\($0)-text)}"
    }.joined()

    private static let rampNames = ["purple", "teal", "coral", "pink", "gray", "blue", "green", "amber", "red"]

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
