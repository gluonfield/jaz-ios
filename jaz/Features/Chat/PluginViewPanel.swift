import SwiftUI

/// A plugin's view in a thread, as desktop's `ViewPanel` shows it in the side
/// panel: it draws a JSON file in the thread's folder and follows that file
/// while the agent works.
struct PluginViewPanel: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.colorScheme) private var colorScheme

    var sessionID: String
    var view: PluginView
    var agentState: ArtifactAgentState
    var onOpenFile: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void
    var onOpenView: (PluginView) -> Void
    var onSendPrompt: (String, [AttachmentUpload]) -> Void

    @State private var file: DataFile?
    @State private var fileRead = false
    @State private var stateRead = false
    @State private var page: Page?
    @State private var notice: String?
    @State private var pageError: String?
    @State private var saver = PluginViewStateSaver()

    /// The view's data file as last read: where it is and its JSON text.
    private struct DataFile: Equatable {
        var path: String
        var json: String
    }

    /// The page as first drawn. Later data reaches it without a reload, so
    /// what the person has typed into the view stays.
    private struct Page: Equatable {
        var document: String
        var built: ArtifactLiveState
    }

    var body: some View {
        Group {
            if let page, let file {
                ArtifactWebView(
                    document: page.document,
                    error: $pageError,
                    built: page.built,
                    live: ArtifactLiveState(data: file.json, agentState: agentState),
                    contentInset: 0,
                    actions: ArtifactActions(
                        openLink: openLink,
                        sendPrompt: onSendPrompt,
                        openView: openSibling,
                        saveViewState: saveViewState
                    )
                )
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("plugin-view")
            } else if fileRead, stateRead {
                ContentUnavailableView(
                    "Nothing to show yet",
                    systemImage: "rectangle.dashed",
                    description: Text("\(view.file) is missing or is not JSON.")
                )
            } else {
                ProgressView()
                    .tint(JazTheme.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading \(view.title)")
            }
        }
        .background(JazTheme.bg)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = notice ?? pageError {
                ErrorNotice(message: message)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .navigationTitle(view.title)
        .task(id: view) {
            await readViewState()
        }
        // The file is read when the view opens, every two seconds while the
        // agent works, and once more when the work ends.
        .task(id: FollowKey(view: view, working: agentState != .idle)) {
            await readFile()
            while agentState != .idle, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await readFile()
            }
        }
        .onChange(of: colorScheme) {
            draw()
        }
    }

    private struct FollowKey: Hashable {
        var view: PluginView
        var working: Bool
    }

    private func readFile() async {
        guard let repository = connection.repository else { return }
        let read = try? await repository.sessionFile(sessionID: sessionID, path: view.file)
        guard !Task.isCancelled else { return }
        // A read that fails or lands mid-write keeps what is already drawn.
        if let read, let json = read.content, json != file?.json, JSONValue(text: json) != nil {
            file = DataFile(path: read.path, json: json)
        }
        fileRead = true
        draw(onlyIfMissing: true)
    }

    /// What the view saved is read once each time it opens. After a failed
    /// read the view opens unable to save, so it cannot replace a file it
    /// never saw; a server without the endpoint behaves the same way.
    private func readViewState() async {
        if view.reference != nil, let repository = connection.repository {
            saver.latest = try? await repository.pluginViewState(sessionID: sessionID, view: view).text
        }
        guard !Task.isCancelled else { return }
        stateRead = true
        draw(onlyIfMissing: true)
    }

    private func draw(onlyIfMissing: Bool = false) {
        guard fileRead, stateRead, let file, !(onlyIfMissing && page != nil) else { return }
        let built = ArtifactLiveState(data: file.json, agentState: agentState)
        page = Page(
            document: ArtifactDocumentBuilder.document(
                for: view.widgetCode,
                colorScheme: colorScheme,
                built: built,
                viewState: saver.latest
            ),
            built: built
        )
    }

    private func openLink(_ href: String) {
        switch DocumentFileResolver.viewLink(href, relativeTo: file?.path) {
        case let .file(reference): onOpenFile(reference)
        case let .web(url): onOpenWebURL(url)
        case nil: break
        }
    }

    private func openSibling(name: String, title: String) {
        guard let reference = view.reference, let repository = connection.repository else { return }
        Task {
            do {
                let target = try await repository.openPluginView(
                    sessionID: sessionID,
                    request: OpenPluginViewRequest(reference: reference, file: view.file, name: name, title: title)
                )
                notice = nil
                onOpenView(target)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func saveViewState(_ text: String) {
        guard saver.latest != nil,
              let state = JSONValue(text: text),
              let repository = connection.repository
        else { return }
        saver.latest = text
        saver.save(state) { [sessionID, view] state in
            try await repository.savePluginViewState(sessionID: sessionID, view: view, state: state)
        } done: { saved in
            notice = saved ? nil : "Could not save your progress in this view."
        }
    }
}

/// Writes a view's saved state. Saves run one at a time and only the newest
/// waits, so a view may save on every keystroke.
@MainActor
final class PluginViewStateSaver {
    /// The JSON text the view holds now; nil while the view cannot save.
    var latest: String?
    private var waiting: JSONValue?
    private var saving = false

    func save(
        _ state: JSONValue,
        write: @escaping (JSONValue) async throws -> Void,
        done: @escaping (Bool) -> Void
    ) {
        waiting = state
        guard !saving else { return }
        saving = true
        Task {
            while let next = waiting {
                waiting = nil
                do {
                    try await write(next)
                    done(true)
                } catch {
                    done(false)
                }
            }
            saving = false
        }
    }
}
