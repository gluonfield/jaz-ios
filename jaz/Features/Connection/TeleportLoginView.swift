import SwiftUI
import WebKit

struct TeleportLoginView: View {
    let challenge: TeleportAuthentication.Challenge
    @State private var address = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red).padding()
                }
                TeleportWebView(challenge: challenge, address: $address, error: $error)
            }
            .navigationTitle("Sign in to Teleport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { TeleportAuthentication.shared.cancel() }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct TeleportWebView: UIViewRepresentable {
    let challenge: TeleportAuthentication.Challenge
    @Binding var address: String
    @Binding var error: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: challenge.origin))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        coordinator.verification?.cancel()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let view: TeleportWebView
        var verification: Task<Void, Never>?

        init(_ view: TeleportWebView) { self.view = view }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url, url.scheme == "https" else { return .cancel }
            if navigationAction.targetFrame?.isMainFrame != false {
                view.address = url.host ?? ""
                view.error = nil
            }
            return .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, navigationAction.request.url?.scheme == "https" {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url,
                  url.scheme == view.challenge.origin.scheme,
                  url.host?.lowercased() == view.challenge.origin.host?.lowercased(),
                  (url.port ?? 443) == (view.challenge.origin.port ?? 443),
                  url.path != "/x-teleport-auth" else { return }
            verification?.cancel()
            verification = Task {
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let scoped = cookies.filter { TeleportAuthentication.isAppCookie($0, for: view.challenge.origin) }
                guard !scoped.isEmpty else { return }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpCookieStorage = nil
                configuration.timeoutIntervalForRequest = 10
                configuration.timeoutIntervalForResource = 15
                let session = URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                var request = URLRequest(url: view.challenge.origin.appendingPathComponent("health"))
                request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: scoped)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                do {
                    let (data, response) = try await session.data(for: request)
                    try Task.checkCancellation()
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          body["ok"] as? Bool == true else { return }
                    _ = TeleportAuthentication.shared.complete(view.challenge.id, browserCookies: scoped)
                } catch {
                    if !Task.isCancelled { view.error = error.localizedDescription }
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            view.error = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            view.error = error.localizedDescription
        }
    }
}
