import SwiftUI

enum ThreadContentDestination: Hashable, Identifiable {
    case overview
    case files
    case file(FileReference)
    case preview(URL?)

    var id: Self { self }
}

/// A file link begins on the file itself; other thread tools have their own entry points.
struct ThreadContentSheet: View {
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    var sessionID: String
    var destination: ThreadContentDestination

    @State private var path: [ThreadContentDestination] = []

    var body: some View {
        NavigationStack(path: $path) {
            content(destination)
                .navigationDestination(for: ThreadContentDestination.self, destination: content)
        }
        .environment(\.transcriptSessionID, sessionID)
        .tint(JazTheme.primary)
    }

    @ViewBuilder
    private func content(_ destination: ThreadContentDestination) -> some View {
        Group {
            switch destination {
            case .overview:
                ThreadOverviewView(sessionID: sessionID)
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

    private func openWebURL(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            dismiss()
            navigation.open(deepLink)
        } else {
            path.append(.preview(url))
        }
    }
}
