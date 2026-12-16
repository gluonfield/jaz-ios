import SwiftUI

struct ArtifactWidgetMenu: ViewModifier {
    let app: PublishedApp
    @Environment(ConnectionStore.self) private var connection
    @Environment(SystemIntegrationStore.self) private var system
    @Environment(ToastStore.self) private var toasts
    @State private var source: ArtifactSource?
    @State private var enabled = false
    @State private var confirmTool = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let source {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(enabled ? "Remove from widgets" : "Make available to widgets") {
                                setEnabled(!enabled, source: source)
                            }
                            if let tool = source.snapshot.widget.tool, source.snapshot.readOnly != true, connection.canWriteWorkspace {
                                Button("Review \(tool)…") { confirmTool = true }
                            }
                        } label: {
                            Label("Widget", systemImage: "rectangle.grid.2x2")
                        }
                    }
                }
            }
            .confirmationDialog("Run \(source?.snapshot.widget.tool ?? "") with no arguments?",
                                isPresented: $confirmTool, titleVisibility: .visible) {
                if let source {
                    Button("Run tool") { Task { await runTool(source) } }
                }
            }
            .onChange(of: [system.widgetReview, source?.reviewLink]) {
                guard let request = system.widgetReview, request == source?.reviewLink,
                      enabled, connection.canWriteWorkspace else { return }
                system.widgetReview = nil
                confirmTool = true
            }
            .task(id: app.contentSource) {
                guard app.contentSource != nil, let repository = connection.appLibraryRepository,
                      let candidate = try? await repository.publishedApps.widget(app.id, installation: system.currentInstallationID),
                      connection.appLibraryRepository === repository, app.contentKey == .digest(candidate.snapshot.bundle)
                else { return }
                source = candidate
                enabled = ArtifactCatalog.sources.contains { $0.id == candidate.id }
            }
    }

    private func setEnabled(_ enable: Bool, source: ArtifactSource) {
        guard source.installation == system.currentInstallationID else { return }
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
        guard let repository = connection.appLibraryRepository, source.installation == system.currentInstallationID,
              let tool = source.snapshot.widget.tool, connection.canWriteWorkspace else { return }
        do {
            let current = try await repository.publishedApps.widget(app.id, installation: source.installation)
            guard repository === connection.appLibraryRepository, current.snapshot.bundle == source.snapshot.bundle,
                  current.snapshot.widget.tool == tool, current.snapshot.readOnly != true, connection.canWriteWorkspace else {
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
