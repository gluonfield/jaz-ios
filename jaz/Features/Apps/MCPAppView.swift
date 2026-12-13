import SwiftUI
import WebKit

/// A sidebar app, such as CRM or Tasks, filling the detail area the way the
/// desktop shows it over the content card.
struct MCPAppView: View {
    var serverID: String
    var tool: String

    @Environment(MCPAppStore.self) private var apps

    var body: some View {
        let entry = apps.app(serverID: serverID, tool: tool)
        Group {
            if let entry {
                MCPAppScreen(host: apps.host(for: entry))
            } else if apps.hasLoaded {
                MCPAppStatus(title: "App unavailable", detail: "Its server is no longer connected.")
            } else {
                ProgressView()
                    .tint(JazTheme.ink3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JazTheme.bg)
        .navigationTitle(entry?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MCPAppScreen: View {
    let host: MCPAppHost

    @Environment(MCPAppStore.self) private var apps
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var bottomInset: CGFloat = 0

    var body: some View {
        ZStack {
            // The page keeps the app transparent until it has painted with the
            // host theme, so the web view itself always stays visible. The app
            // runs under the home indicator and learns its inset.
            MCPAppWebView(webView: host.webView)
                .ignoresSafeArea(.container, edges: .bottom)
                .ignoresSafeArea(.keyboard)

            switch host.phase {
            case .loading:
                ProgressView()
                    .tint(JazTheme.ink3)
            case .ready:
                EmptyView()
            case .unsupported:
                MCPAppStatus(title: "Can't open \(host.entry.title)", detail: "This app doesn't support full-screen display.")
            case let .failed(message):
                MCPAppStatus(title: "Couldn't open \(host.entry.title)", detail: message) {
                    Task { await host.activate() }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.safeAreaInsets.bottom
        } action: { inset in
            bottomInset = inset
            host.setEnvironment(colorScheme: colorScheme, bottomInset: inset)
        }
        .onChange(of: colorScheme, initial: true) {
            host.setEnvironment(colorScheme: colorScheme, bottomInset: bottomInset)
        }
        .task { [apps] in
            host.openURL = { [openURL] url in openURL(url) }
            let serverID = host.entry.serverID
            host.openDeepLink = { [weak apps, navigation] link in
                guard let apps, let target = apps.app(serverID: serverID, tool: link.tool) else { return }
                navigation.showApp(target)
                apps.host(for: target).deepLink(link.path)
            }
            await host.activate()
        }
    }
}

private struct MCPAppStatus: View {
    var title: String
    var detail: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(detail)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
            if let retry {
                Button("Retry", action: retry)
                    .font(JazFont.ui(13, weight: .semibold))
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JazTheme.bg)
    }
}

/// Places the host's long-lived web view in a fresh container each time the
/// app is shown, so leaving and returning keeps the running app.
struct MCPAppWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if webView.superview !== container {
            attach(to: container)
        }
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        for subview in container.subviews {
            subview.removeFromSuperview()
        }
    }

    private func attach(to container: UIView) {
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }
}
