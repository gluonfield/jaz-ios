import SwiftUI

struct ThreadWebPreviewView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ThreadContextStore.self) private var context
    @Environment(SessionStore.self) private var sessions
    @Environment(\.openURL) private var openURL

    var sessionID: String
    var initialURL: URL?

    @State private var address = ""
    @State private var destination: PreviewDestination?
    @State private var loading = false
    @State private var error: String?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var command: PreviewWebCommand?
    @State private var requestID: UUID?

    private struct PreviewIdentity: Hashable {
        var revision: UUID
        var scope: String?
    }

    private struct PreviewDestination {
        var url: URL
        var identity: PreviewIdentity
    }

    private var identity: PreviewIdentity {
        PreviewIdentity(revision: connection.connectionRevision, scope: connection.cacheScopeKey)
    }

    private var url: URL? {
        destination?.identity == identity ? destination?.url : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("URL or localhost:3000", text: $address)
                    .font(.subheadline)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(openAddress)
                    .accessibilityLabel("Preview address")
                Button("Go", systemImage: "arrow.right", action: openAddress)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(address.trimmed.isEmpty)
            }
            .padding(.horizontal, 16)
            .background(JazTheme.surface)

            if let error {
                ErrorNotice(message: error).padding(16)
            }

            if let url {
                PreviewWebView(
                    url: url,
                    command: command,
                    loading: $loading,
                    error: $error,
                    canGoBack: $canGoBack,
                    canGoForward: $canGoForward,
                    currentURL: $address
                )
            } else if loading {
                SkeletonRows(count: 8)
                    .padding()
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if suggestions.isEmpty {
                ContentUnavailableView("Open a web preview", systemImage: "globe", description: Text("Enter a web address or a local server URL."))
            } else {
                List(suggestions, id: \.absoluteString) { suggestion in
                    Button { open(suggestion) } label: {
                        Label(suggestion.absoluteString, systemImage: "link")
                            .lineLimit(2)
                    }
                }
            }
        }
        .background(JazTheme.bg)
        .navigationTitle("Web preview")
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Back", systemImage: "chevron.left") { command = PreviewWebCommand(action: .back) }
                    .disabled(!canGoBack)
                Button("Forward", systemImage: "chevron.right") { command = PreviewWebCommand(action: .forward) }
                    .disabled(!canGoForward)
                Spacer()
                Button(loading ? "Stop" : "Reload", systemImage: loading ? "xmark" : "arrow.clockwise") {
                    command = PreviewWebCommand(action: loading ? .stop : .reload)
                }
                .disabled(url == nil)
                Button("Open in browser", systemImage: "safari") {
                    if let current = PreviewURLParser.normalized(address) { openURL(current) }
                }
                .disabled(url == nil)
            }
        }
        .task {
            if let initialURL { open(initialURL) }
        }
        .onChange(of: identity) {
            destination = nil
            requestID = nil
            address = ""
            error = nil
            loading = false
            canGoBack = false
            canGoForward = false
            command = nil
        }
    }

    private var suggestions: [URL] {
        guard url == nil, !loading, let detail = sessions.details[sessionID] else { return [] }
        var seen = Set<URL>()
        return detail.messages.suffix(120).reversed().flatMap {
            PreviewURLParser.urls(in: $0.content ?? "")
        }.filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    private func openAddress() {
        guard let url = PreviewURLParser.normalized(address) else {
            error = "Enter an http or https URL."
            return
        }
        open(url)
    }

    private func open(_ target: URL) {
        let token = UUID()
        let startingIdentity = identity
        requestID = token
        address = target.absoluteString
        error = nil
        loading = true
        Task {
            do {
                let resolved = try await context.previewURL(for: target)
                guard requestID == token, identity == startingIdentity else { return }
                destination = PreviewDestination(url: resolved, identity: startingIdentity)
                loading = false
            } catch {
                guard requestID == token, identity == startingIdentity else { return }
                loading = false
                self.error = error.localizedDescription
            }
        }
    }
}
