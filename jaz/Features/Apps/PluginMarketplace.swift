import SwiftUI

struct PluginMarketplace: View {
    @Binding var path: [String]
    @Environment(PluginStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error = store.loadError {
                    Text(error)
                    Button("Retry") { Task { await store.refresh() } }
                }
                ForEach(store.catalog.filter(matches)) { plugin in
                    NavigationLink(value: plugin.id) {
                        PluginLabel(plugin: plugin)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search plugins")
            .refreshable { await store.refresh() }
            .navigationTitle("Marketplace")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let plugin = store.catalog.first(where: { $0.id == id }) {
                    List {
                        HStack {
                            PluginLabel(plugin: plugin)
                            Spacer()
                            PluginActionButton(plugin: plugin)
                        }
                        if let description = plugin.description { Text(description) }
                        if let author = plugin.author { LabeledContent("Author", value: author) }
                        if let source = plugin.source { LabeledContent("Source", value: source.repository) }
                        if let reason = plugin.auth?.reason { Text(reason) }
                    }
                    .navigationTitle("Plugin details")
                    .navigationBarTitleDisplayMode(.inline)
                } else {
                    ContentUnavailableView("Plugin unavailable", systemImage: "puzzlepiece")
                }
            }
        }
    }

    private func matches(_ plugin: Plugin) -> Bool {
        query.isEmpty || plugin.displayName.localizedCaseInsensitiveContains(query) ||
            plugin.description?.localizedCaseInsensitiveContains(query) == true
    }
}

struct PluginLabel: View {
    let plugin: Plugin

    var body: some View {
        HStack(spacing: 10) {
            PluginIcon(plugin: plugin, side: 24)
            Text(plugin.displayName).font(.body.weight(.medium)).lineLimit(2)
        }
    }
}

struct PluginIcon: View {
    let plugin: Plugin
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if plugin.origin == "builtin", let icon = UIImage(named: "Plugin-" + plugin.id) {
                Image(uiImage: icon).resizable().scaledToFit()
            } else if let image {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
            } else {
                Text(plugin.displayName.prefix(2).uppercased()).font(.caption2.bold())
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .task(id: plugin.iconDataURL) {
            image = nil
            guard let icon = plugin.iconDataURL, icon.hasPrefix("data:image/") else { return }
            let rendered = await MCPAppIconRenderer.shared.image(for: icon, side: side)
            if !Task.isCancelled { image = rendered }
        }
    }
}

struct PluginActionButton: View {
    let plugin: Plugin
    @Environment(PluginStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var qr: PluginQR?

    var body: some View {
        Group {
            if let action = store.action(for: plugin) {
                Button(action.rawValue) {
                    Task { await perform(action) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.busy != nil)
            } else {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $qr) { PluginQRSheet(start: $0) }
        .alert("Couldn’t update \(plugin.displayName)", isPresented: .init(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") {} } message: { Text(error ?? "") }
    }

    private var status: String {
        if plugin.installed == false { return "Admin required" }
        if plugin.enabled == false { return "Disabled" }
        if plugin.auth?.connected == true { return "Connected" }
        if plugin.auth?.kind == "api_key" { return "Setup required" }
        return plugin.auth == nil ? "Installed" : "Unavailable"
    }

    private func perform(_ action: PluginStore.Action) async {
        do {
            guard let start = try await store.perform(action, on: plugin) else { return }
            if let url = start.auth_url, url.scheme == "https" {
                openURL(url)
            } else if let session = start.qr {
                qr = session
            } else {
                throw APIError.invalidResponse
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
