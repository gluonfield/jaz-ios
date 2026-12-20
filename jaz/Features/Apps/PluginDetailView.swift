import SwiftUI

/// One plugin: where it stands, its accounts and settings, and everything a
/// person can do with it.
struct PluginDetailView: View {
    let plugin: Plugin
    @Environment(PluginStore.self) private var store
    @Environment(ConnectionStore.self) private var connection
    @State private var confirmsDisconnect = false
    @State private var error: String?

    private var isInstalled: Bool { plugin.installed != false }

    var body: some View {
        List {
            overview
            if !plugin.accounts.isEmpty { accounts }
            if isInstalled, store.canWrite, let variables = plugin.configVariables, !variables.isEmpty {
                PluginSettingsSection(variables: variables, saved: plugin.configSet ?? [:]) { values in
                    await change { try await store.save(values, for: plugin) }
                }
            }
            if isInstalled, plugin.auth == nil, store.offersSwitch {
                Section {
                    Toggle("Enabled", isOn: Binding(
                        get: { plugin.enabled != false },
                        set: { enabled in Task { await change { try await store.setEnabled(enabled, plugin) } } }
                    ))
                }
            }
            details
            if store.canManage, plugin.isRemovable {
                Section {
                    Button(connection.isCloud ? "Disconnect for everyone" : "Disconnect", role: .destructive) { confirmsDisconnect = true }
                        .confirmationDialog("Disconnect \(plugin.displayName)?", isPresented: $confirmsDisconnect, titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) {
                                Task { await change { try await store.remove(plugin) } }
                            }
                        } message: {
                            if connection.isCloud { Text("It’s disconnected for everyone in this workspace.") }
                        }
                }
            }
        }
        .toggleStyle(.systemGreen)
        .disabled(store.busy != nil)
        .navigationTitle(plugin.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .pluginFailure($error, plugin)
    }

    private var overview: some View {
        Section {
            HStack(spacing: 14) {
                PluginIcon(plugin: plugin, side: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plugin.displayName).font(.title3.weight(.semibold))
                    PluginStatusLabel(status: store.status(of: plugin))
                }
            }
            .padding(.vertical, 4)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if let description = plugin.description?.nilIfEmpty { Text(description) }
            if let reason = plugin.auth?.reason?.nilIfEmpty {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
            // With an account linked, another is added below the ones there.
            if plugin.accounts.isEmpty { nextStep }
        }
    }

    @ViewBuilder
    private var nextStep: some View {
        if let action = store.action(for: plugin) {
            PluginActionButton(plugin: plugin, action: action)
                .labelStyle(.titleOnly)
        }
    }

    private var accounts: some View {
        Section(plugin.accounts.count == 1 ? "Account" : "Accounts") {
            ForEach(plugin.accounts) { account in
                PluginAccountRow(
                    name: account.name ?? plugin.displayName, detail: account.detail,
                    disconnect: store.canWrite ? { await change { try await store.disconnect(account, from: plugin) } } : nil
                )
            }
            nextStep
        }
    }

    private var details: some View {
        Section("Details") {
            if let author = plugin.author?.nilIfEmpty { LabeledContent("Author", value: author) }
            if plugin.category != nil { LabeledContent("Category", value: plugin.categoryTitle) }
            LabeledContent("Source", value: plugin.source?.repository ?? "Built-in")
        }
    }

    @discardableResult
    private func change(_ body: () async throws -> Void) async -> Bool {
        do {
            try await body()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

/// A linked account, with a way to disconnect it for someone who may.
private struct PluginAccountRow: View {
    let name: String
    let detail: String?
    let disconnect: (() async -> Void)?
    @State private var confirms = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let disconnect {
                Button("Disconnect", role: .destructive) { confirms = true }
                    .buttonStyle(.borderless)
                    .font(.footnote)
                    .accessibilityLabel("Disconnect \(name)")
                    .confirmationDialog("Disconnect \(name)?", isPresented: $confirms, titleVisibility: .visible) {
                        Button("Disconnect", role: .destructive) { Task { await disconnect() } }
                    }
            }
        }
    }
}

/// The values a plugin asks for, such as an API key. A saved value is never
/// sent back, so a blank field keeps it.
private struct PluginSettingsSection: View {
    let variables: [Plugin.ConfigVariable]
    let saved: [String: Bool]
    let save: ([String: String]) async -> Bool
    @State private var values: [String: String] = [:]

    private var entered: [String: String] { values.filter { !$0.value.trimmed.isEmpty } }

    var body: some View {
        Section("Configuration") {
            ForEach(variables, id: \.name) { variable in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(variable.name).font(JazFont.mono(13, weight: .medium))
                        Spacer()
                        if saved[variable.name] == true {
                            Text("Configured").foregroundStyle(JazTheme.ok)
                        } else if variable.required == true {
                            Text("Required").foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                    if let description = variable.description?.nilIfEmpty {
                        Text(description).font(.footnote).foregroundStyle(.secondary)
                    }
                    field(for: variable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            Button("Save") {
                Task {
                    if await save(entered) { values = [:] }
                }
            }
            .disabled(entered.isEmpty)
        }
    }

    @ViewBuilder
    private func field(for variable: Plugin.ConfigVariable) -> some View {
        let text = Binding(get: { values[variable.name] ?? "" }, set: { values[variable.name] = $0 })
        let prompt = saved[variable.name] == true ? "Leave blank to keep the saved value" : "Enter \(variable.name)"
        if variable.secret == true {
            SecureField(prompt, text: text)
        } else {
            TextField(prompt, text: text)
        }
    }
}
