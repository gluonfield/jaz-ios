import SwiftUI

/// A thread's frame: the transcript above the composer dock. New Chat draws a
/// just-sent first message in the same frame, so the thread replaces it in
/// place.
struct ThreadScaffold<Transcript: View, Dock: View>: View {
    @ViewBuilder var transcript: Transcript
    @ViewBuilder var dock: Dock

    var body: some View {
        VStack(spacing: 0) {
            transcript
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The dock sizes first, so a growing message or its attachments
            // take height from the transcript, never from each other.
            dock
                .padding(.bottom, 6)
                .layoutPriority(1)
        }
        .composerPopoverHost()
    }
}

extension View {
    /// The reading column a transcript's turns sit in.
    func transcriptColumn() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

/// A thread's toolbar: start a new chat, and the thread's actions.
struct ThreadToolbar: ToolbarContent {
    var findOpen = false
    var canCreateChat = true
    var onNewChat: () -> Void
    var onFind: () -> Void = {}
    var onShowOverview: () -> Void = {}
    var onShowSwarm: (() -> Void)?
    var onShowFiles: () -> Void = {}
    var onShowPreview: () -> Void = {}
    var onShowTokenUsage: () -> Void = {}
    /// The plugin views the thread has shown, as desktop's titlebar lists them.
    var pluginViews: [PluginView] = []
    var onShowPluginView: (PluginView) -> Void = { _ in }

    var body: some ToolbarContent {
        if canCreateChat {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onNewChat) {
                    Image(systemName: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityLabel("Start new chat")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if !pluginViews.isEmpty {
                    Section {
                        ForEach(pluginViews, id: \.self) { view in
                            Button {
                                onShowPluginView(view)
                            } label: {
                                Label(view.title, systemImage: "rectangle.3.group")
                            }
                        }
                    }
                }

                Button(action: onFind) {
                    Label(findOpen ? "Close find" : "Find", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(action: onShowFiles) {
                    Label("Files", systemImage: "folder")
                }

                Button(action: onShowPreview) {
                    Label("Web preview", systemImage: "globe")
                }

                Button(action: onShowOverview) {
                    Label("Overview", systemImage: "info.circle")
                }

                if let onShowSwarm {
                    Button(action: onShowSwarm) {
                        Label("Swarm overview", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }

                Button(action: onShowTokenUsage) {
                    Label("Token usage", systemImage: "chart.bar")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More thread actions")
        }
    }
}

/// Measure the small opening window exactly. Once the reader reveals more
/// history or searches across pages, measure the expanded rows on demand.
struct TranscriptHistoryStack<Content: View>: View {
    var lazy: Bool
    var spacing: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        if lazy {
            LazyVStack(alignment: .leading, spacing: spacing) { content }
        } else {
            VStack(alignment: .leading, spacing: spacing) { content }
        }
    }
}
