import SwiftUI

/// A plugin's own page, such as Tenders, filling the detail area as desktop's
/// `/plugins/$plugin` route does. The page draws one item for each folder
/// whose threads show the plugin's views and follows them while it is open.
struct PluginPageView: View {
    var name: String
    var refreshEvery = Duration.seconds(5)

    @Environment(ConnectionStore.self) private var connection
    @Environment(PluginStore.self) private var plugins
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.openURL) private var openURL

    @State private var page: PluginPage?
    @State private var failure: String?
    @State private var pageError: String?

    private var title: String {
        plugins.page(named: name)?.displayName ?? name
    }

    var body: some View {
        Group {
            if let page {
                ArtifactWebView(
                    code: page.view,
                    error: $pageError,
                    live: ArtifactLiveState(data: JSONValue.object(["items": page.items]).text),
                    contentInset: 0,
                    sandboxedNavigation: true,
                    actions: ArtifactActions(openLink: openLink, sendPrompt: startThread)
                )
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("plugin-page")
            } else if let failure {
                ContentUnavailableView(
                    "Couldn’t open \(title)",
                    systemImage: "exclamationmark.triangle",
                    description: Text(failure)
                )
            } else {
                ProgressView()
                    .tint(JazTheme.ink3)
                    .accessibilityLabel("Loading \(title)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JazTheme.bg)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let pageError {
                ErrorNotice(message: pageError)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await read()
                try? await Task.sleep(for: refreshEvery)
            }
        }
    }

    /// A failed read keeps the page as last drawn.
    private func read() async {
        guard let repository = connection.repository else { return }
        do {
            let next = try await repository.pluginPage(name: name)
            guard !Task.isCancelled else { return }
            if next != page {
                page = next
            }
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }

    /// The page's prompt and picked files open in a new chat, to be read
    /// before they are sent.
    private func startThread(_ text: String, _ files: [AttachmentUpload]) {
        navigation.showNewChat(draft: NewChatDraft(text: text, attachments: files))
    }

    /// `/sessions/<id>` or `/threads/<id>` opens that thread; an address on the web opens outside.
    private func openLink(_ href: String) {
        if let session = href.wholeMatch(of: /\/(?:sessions|threads)\/([^\/?#]+)/)?.1 {
            navigation.selectSession(String(session))
        } else if case let .web(url) = DocumentFileResolver.viewLink(href, relativeTo: nil) {
            openURL(url)
        }
    }
}
