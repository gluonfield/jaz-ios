import SwiftUI

struct ArtifactWidgetMenu: ViewModifier {
    let app: PublishedApp
    @Environment(ConnectionStore.self) private var connection
    @Environment(SystemIntegrationStore.self) private var system
    @Environment(ToastStore.self) private var toasts
    @State private var source: ArtifactSource?
    @State private var enabled = false
    @State private var pendingReview: ArtifactSource?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let source, matches(source) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(enabled ? "Remove from widgets" : "Make available to widgets") {
                                setEnabled(!enabled, source: source)
                            }
                            if let tool = source.snapshot.widget.tool, source.reviewLink != nil, connection.canWriteWorkspace {
                                Button("Review \(tool)…") { pendingReview = source }
                            }
                        } label: {
                            Label("Widget", systemImage: "rectangle.grid.2x2")
                        }
                    }
                }
            }
            .confirmationDialog("Run \(pendingReview?.snapshot.widget.tool ?? "") with no arguments?",
                                isPresented: Binding(get: { pendingReview != nil }, set: { if !$0 { pendingReview = nil } }),
                                titleVisibility: .visible, presenting: pendingReview) { reviewed in
                Button("Run tool") { Task { await runTool(reviewed) } }
            }
            .onChange(of: [system.widgetReview, source?.reviewLink], initial: true) {
                guard let request = system.widgetReview, request == source?.reviewLink,
                      enabled, connection.canWriteWorkspace else { return }
                system.widgetReview = nil
                pendingReview = source
            }
            .task(id: app.contentSource) {
                pendingReview = nil
                source = nil
                enabled = false
                guard app.contentSource != nil, let repository = connection.appLibraryRepository,
                      let candidate = try? await repository.publishedApps.widget(app.id, installation: system.currentInstallationID),
                      !Task.isCancelled, connection.appLibraryRepository === repository,
                      matches(candidate)
                else { return }
                source = candidate
                enabled = ArtifactCatalog.sources.contains { $0.id == candidate.id }
            }
    }

    private func matches(_ source: ArtifactSource) -> Bool {
        source.installation == system.currentInstallationID &&
        source.snapshot.id == app.id && app.contentKey == .digest(source.snapshot.bundle)
    }

    private func setEnabled(_ enable: Bool, source: ArtifactSource) {
        guard matches(source) else { return }
        var sources = ArtifactCatalog.sources.filter { $0.installation == source.installation && $0.id != source.id }
        if enable { sources.append(source) }
        do {
            try ArtifactCatalog.save(sources)
            enabled = enable
            if enable { toasts.show("Add the Jaz Artifact widget, then choose \(app.title) in Edit Widget.") }
        } catch {
            toasts.show(error.localizedDescription, style: .danger)
        }
    }

    private func runTool(_ source: ArtifactSource) async {
        guard let repository = connection.appLibraryRepository, matches(source),
              let tool = source.snapshot.widget.tool, connection.canWriteWorkspace else { return }
        do {
            let current = try await repository.publishedApps.widget(app.id, installation: source.installation)
            guard repository === connection.appLibraryRepository, matches(current),
                  let link = current.reviewLink, link == source.reviewLink,
                  current.snapshot.widget.tool == tool, connection.canWriteWorkspace else {
                throw PublishedAppsAPI.ContentError.changed
            }
            let call = try AppBridgeCall(method: "tools.call", params: ["tool": .string(tool)], app: app)
            let data = try await repository.publishedApps.bridge(appID: app.id, call)
            let result = try JSONDecoder().decode(JSONValue.self, from: data)
            if result.object?["result"]?.object?["isError"] == .bool(true) {
                toasts.show("Tool failed", style: .danger)
            } else {
                toasts.show("Tool finished", style: .success)
            }
        } catch {
            toasts.show(error.localizedDescription, style: .danger)
        }
    }
}
