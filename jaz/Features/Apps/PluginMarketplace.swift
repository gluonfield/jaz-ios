import SwiftUI

/// Every plugin the connected server offers: what is connected first, with
/// its accounts, then the rest.
struct PluginMarketplace: View {
    @Binding var path: [String]
    @Environment(PluginStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let sections = PluginSection.sections(of: store.catalog, matching: query)
        NavigationStack(path: $path) {
            List {
                if let error = store.loadError {
                    Text(error)
                    Button("Retry") { Task { await store.refresh() } }
                }
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.plugins) { plugin in
                            NavigationLink(value: plugin.id) {
                                PluginRow(plugin: plugin)
                            }
                            // Every divider starts at the names, whatever the icon.
                            .alignmentGuide(.listRowSeparatorLeading) { _ in PluginLabel.textInset }
                        }
                    }
                }
            }
            .overlay {
                if sections.isEmpty, store.loadError == nil {
                    if store.loading {
                        ProgressView()
                    } else if query.isEmpty {
                        ContentUnavailableView("No plugins available", systemImage: "puzzlepiece")
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search plugins")
            .refreshable { await store.refreshMarketplaces() }
            .navigationTitle("Marketplace")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let plugin = store.plugin(id) {
                    PluginDetailView(plugin: plugin)
                } else {
                    ContentUnavailableView("Plugin unavailable", systemImage: "puzzlepiece")
                }
            }
        }
    }
}

private struct PluginRow: View {
    let plugin: Plugin
    @Environment(PluginStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            PluginLabel(plugin: plugin)
                .frame(maxWidth: .infinity, alignment: .leading)
            // Another account is added from the plugin's own page.
            if plugin.auth?.connected == true {
                PluginStatusLabel(status: store.status(of: plugin))
            } else {
                PluginNextStep(plugin: plugin)
                    .buttonStyle(.borderless)
                    .labelStyle(PlusLabelStyle())
            }
        }
    }
}

/// The + alone, a full-size target in a row no taller than the others.
private struct PlusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .padding(.vertical, -4)
    }
}

/// A plugin's icon and name over its accounts, or what it is for.
struct PluginLabel: View {
    static let textInset: CGFloat = iconSide + spacing
    private static let iconSide: CGFloat = 28
    private static let spacing: CGFloat = 12

    let plugin: Plugin

    var body: some View {
        HStack(spacing: Self.spacing) {
            PluginIcon(plugin: plugin, side: Self.iconSide)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if let summary = plugin.summary {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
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

struct PluginStatusLabel: View {
    let status: PluginStatus

    var body: some View {
        HStack(spacing: 4) {
            switch status {
            case .connected:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(JazTheme.ok)
            case .setupRequired:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(JazTheme.warning)
            default:
                EmptyView()
            }
            Text(status.title).foregroundStyle(.secondary)
        }
        .font(.footnote)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The button for what a person can do next with a plugin, or where it stands
/// when there is nothing to do.
struct PluginNextStep: View {
    let plugin: Plugin
    @Environment(PluginStore.self) private var store

    var body: some View {
        if let action = store.action(for: plugin) {
            PluginActionButton(plugin: plugin, action: action)
        } else {
            PluginStatusLabel(status: store.status(of: plugin))
        }
    }
}

/// Takes a plugin's next step, showing its QR code or what went wrong.
struct PluginActionButton: View {
    let plugin: Plugin
    let action: PluginStore.Action
    @Environment(PluginStore.self) private var store
    @State private var error: String?
    @State private var qr: PluginQRSession?

    var body: some View {
        Button {
            Task { await perform() }
        } label: {
            Label(title, systemImage: "plus")
                .opacity(store.busy == plugin.id ? 0 : 1)
                .overlay {
                    if store.busy == plugin.id { ProgressView() }
                }
        }
        .accessibilityLabel("\(title) \(plugin.displayName)")
        .disabled(store.busy != nil)
        .sheet(item: $qr) { PluginQRSheet(session: $0) }
        .pluginFailure($error, plugin)
    }

    private var title: String {
        switch action {
        case .install: "Connect"
        case .enable: "Enable"
        case .connect: plugin.auth?.connected == true ? "Add account" : "Connect"
        }
    }

    private func perform() async {
        do {
            qr = try await store.perform(action, on: plugin)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension View {
    /// Says why a change to a plugin failed.
    func pluginFailure(_ message: Binding<String?>, _ plugin: Plugin) -> some View {
        alert("Couldn’t update \(plugin.displayName)", isPresented: .init(
            get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
