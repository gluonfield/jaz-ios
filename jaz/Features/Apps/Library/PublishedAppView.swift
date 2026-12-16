import SwiftUI

/// A published app, opened: a board shows its tiles, a document reads as
/// one, and a page runs in its sandbox.
struct PublishedAppView: View {
    let appID: String

    @Environment(AppLibraryStore.self) private var library

    var body: some View {
        Group {
            if let app = library.app(id: appID) {
                if app.isBoard {
                    BoardDetailView(boardID: appID)
                } else {
                    AppContentView(app: app)
                        .id(app.contentSource)
                }
            } else if library.hasLoaded || library.error != nil {
                ContentUnavailableView(
                    "App unavailable",
                    systemImage: "square.dashed",
                    description: Text(library.error ?? "It may have been deleted, or you no longer have access.")
                )
            } else {
                ProgressView()
                    .tint(JazTheme.ink3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JazTheme.bg.ignoresSafeArea())
        .task(id: appID) {
            // An app opened by link may come before the library has been read.
            if library.app(id: appID) == nil {
                await library.refresh()
            }
        }
    }
}

/// What a page or a document shows: the published bundle's entry file.
private struct AppContentView: View {
    let app: PublishedApp

    @Environment(ConnectionStore.self) private var connection
    @Environment(AppLibraryStore.self) private var library

    /// Bumped to start a page again from its first state.
    @State private var restarts = 0

    private var state: AppLibraryStore.ContentState? {
        app.contentSource.flatMap { library.contents[$0] }
    }

    var body: some View {
        content
            .navigationTitle(app.title)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(ArtifactWidgetMenu(app: app))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        restarts += 1
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(library.isLoading)
                    .accessibilityLabel("Reload app")
                }
            }
            .task(id: app.contentSource) {
                guard let source = app.contentSource else { return }
                await library.loadContent(source)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case let .loaded(.html(code)):
            // A page keeps its state until it is reloaded or published again.
            AppPageView(app: app, code: code, repository: connection.appLibraryRepository)
                .id(restarts)
        case let .loaded(.markdown(text)):
            AppDocumentView(text: text)
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn’t open \(app.title)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") {
                    Task { await reload() }
                }
            }
        case .loading:
            ProgressView()
                .tint(JazTheme.ink3)
                .accessibilityLabel("Loading \(app.title)")
        case nil:
            if app.contentSource == nil {
                ContentUnavailableView(
                    "Not published yet",
                    systemImage: "hourglass",
                    description: Text(app.loopID?.isEmpty == false ? "Its routine has not run yet." : "This app has no published content.")
                )
            } else {
                Color.clear
            }
        }
    }

    /// Reads the library again, so content published meanwhile is what is
    /// shown, and tries a failed read once more.
    private func reload() async {
        await library.refresh()
        if let source = library.app(id: app.id)?.contentSource {
            await library.loadContent(source)
        }
    }
}

extension ArtifactDocumentBuilder {
    /// The margin a published page gets: a whole document frames itself, a
    /// fragment gets a comfortable one, as inline in a chat.
    static func appPageInset(for code: String) -> CGFloat {
        isFullHTMLDocument(code) ? 0 : 16
    }
}

/// A published page, running edge to edge in its sandbox.
private struct AppPageView: View {
    let app: PublishedApp
    let code: String

    @Environment(\.openURL) private var openURL

    @State private var bridge: AppBridgeHost
    @State private var pageError: String?

    init(app: PublishedApp, code: String, repository: (any AppLibraryRepository)?) {
        self.app = app
        self.code = code
        _bridge = State(initialValue: AppBridgeHost(app: app, repository: repository))
    }

    var body: some View {
        ArtifactWebView(
            code: code,
            error: $pageError,
            contentInset: ArtifactDocumentBuilder.appPageInset(for: code),
            appBridge: bridge,
            actions: ArtifactActions(openLink: openLink)
        )
        .ignoresSafeArea(.container, edges: .bottom)
        .accessibilityIdentifier("published-app-page")
        .safeAreaInset(edge: .top, spacing: 0) {
            if let pageError {
                ErrorNotice(message: pageError)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .confirmsSharedWrites(of: bridge)
    }

    /// An address on the web opens outside; a page never leaves its sandbox.
    private func openLink(_ href: String) {
        if case let .web(url) = DocumentFileResolver.artifactLink(href, relativeTo: nil) {
            openURL(url)
        }
    }
}

/// A published document, read natively: its artifacts and maps draw live.
private struct AppDocumentView: View {
    let text: String

    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 17

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                MarkdownText(text: text, fontSize: fontSize, onOpenWebURL: { openURL($0) })
                    .environment(\.markdownArtifactMode, .live)
                    .environment(\.markdownOpenAnchor, { proxy.scrollTo($0, anchor: .top) })
                    .padding(.horizontal, 22)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("published-app-document")
    }
}
