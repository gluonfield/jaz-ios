import SwiftUI

struct InlineMCPAppView: View {
    let app: MCPAppEvent
    let sendPrompt: (String) -> Void

    @Environment(ConnectionStore.self) private var connection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var host: MCPAppHost?
    @State private var expanded = true

    var body: some View {
        let entry = app.entry
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    expanded.toggle()
                }
            } label: {
                ActivityRowLabel(
                    icon: .layoutDashboard, pluginIcon: entry.icon, title: entry.title,
                    running: host?.phase == .loading, expandable: true, open: expanded
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded, let host {
                switch host.phase {
                case .ready, .loading:
                    MCPAppWebView(webView: host.webView)
                        .frame(height: host.height)
                        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                case let .failed(message):
                    fallback(message, host: host)
                case .unsupported:
                    fallback("This app doesn’t support inline display.", host: host)
                }
            }
        }
        .task(id: expanded ? app : nil) {
            host?.close()
            host = nil
            guard expanded else { return }
            let next = MCPAppHost(.inline(app), connection: connection)
            host = next
            next.openURL = { [openURL] url in openURL(url) }
            next.sendPrompt = sendPrompt
            next.setEnvironment(colorScheme: colorScheme, bottomInset: 0)
            await next.activate()
        }
        .onChange(of: colorScheme) {
            host?.setEnvironment(colorScheme: colorScheme, bottomInset: 0)
        }
        .onDisappear {
            host?.close()
            host = nil
        }
    }

    private func fallback(_ message: String, host: MCPAppHost) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = app.fallbackText {
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .foregroundStyle(JazTheme.ink)
            }
            Text(message)
                .foregroundStyle(JazTheme.ink3)
            Button("Retry") {
                Task { await host.activate() }
            }
            .font(JazFont.ui(14, weight: .semibold))
        }
        .font(JazFont.ui(14))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jazPanelBackground()
    }
}
