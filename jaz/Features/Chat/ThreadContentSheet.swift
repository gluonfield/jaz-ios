import SwiftUI

enum ThreadContentDestination: Hashable, Identifiable {
    case overview
    case swarm
    case files
    case file(FileReference)
    case preview(URL?)
    case view(PluginView)
    /// A published app, by its id.
    case app(String)
    case widget(ArtifactEvent)

    var id: Self { self }
}

/// A file link begins on the file itself; other thread tools have their own entry points.
struct ThreadContentSheet: View {
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    var sessionID: String
    var destination: ThreadContentDestination
    var swarmOverview: SwarmOverview? = nil
    var onSwarmUnavailable: () -> Void = {}
    /// What the thread's agent is doing, for a plugin's view to follow.
    var agentState = ArtifactAgentState.idle
    var onSendPrompt: (String, [AttachmentUpload]) -> Void = { _, _ in }

    @State private var path: [ThreadContentDestination] = []

    var body: some View {
        NavigationStack(path: $path) {
            content(destination)
                .navigationDestination(for: ThreadContentDestination.self, destination: content)
        }
        .environment(\.transcriptSessionID, sessionID)
        // An app opens on top of what the sheet shows.
        .environment(\.openPublishedApp, OpenPublishedAppAction(sessionID: sessionID) { path.append(.app($0)) })
        .tint(JazTheme.primary)
    }

    @ViewBuilder
    private func content(_ destination: ThreadContentDestination) -> some View {
        Group {
            switch destination {
            case .overview:
                ThreadOverviewView(sessionID: sessionID)
            case .swarm:
                SwarmOverviewView(sessionID: sessionID, overview: swarmOverview, onUnavailable: onSwarmUnavailable)
            case .files:
                ThreadFilesView(sessionID: sessionID, onOpenFile: openFile)
            case let .file(reference):
                DocumentReaderView(
                    sessionID: sessionID,
                    reference: reference,
                    onOpenFile: openFile,
                    onOpenWebURL: openWebURL
                )
            case let .preview(url):
                ThreadWebPreviewView(sessionID: sessionID, initialURL: url)
            case let .view(view):
                PluginViewPanel(
                    sessionID: sessionID,
                    view: view,
                    agentState: agentState,
                    onOpenFile: openFile,
                    onOpenWebURL: openWebURL,
                    onOpenView: openView,
                    onSendPrompt: onSendPrompt
                )
            case let .app(appID):
                PublishedAppView(appID: appID)
            case let .widget(artifact):
                ArtifactPreview(
                    artifact: artifact,
                    onOpenLink: { href in
                        switch DocumentFileResolver.artifactLink(href, relativeTo: nil) {
                        case let .file(reference): openFile(reference)
                        case let .web(url): openWebURL(url)
                        case nil: break
                        }
                    },
                    onSendPrompt: { text in
                        onSendPrompt(text, [])
                        dismiss()
                    }
                )
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Close")
            }
        }
    }

    private func openFile(_ reference: FileReference) {
        path.append(.file(reference))
    }

    /// Each plugin view has one place in the sheet, as it has one tab on
    /// desktop: opening it again returns to it.
    private func openView(_ view: PluginView) {
        let target = ThreadContentDestination.view(view)
        if destination == target {
            path = []
        } else if let index = path.firstIndex(of: target) {
            path = Array(path[...index])
        } else {
            path.append(target)
        }
    }

    private func openWebURL(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            dismiss()
            navigation.open(deepLink)
        } else {
            path.append(.preview(url))
        }
    }
}
