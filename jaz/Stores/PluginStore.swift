import Foundation
import Observation

@MainActor
@Observable
final class PluginStore {
    private let connection: ConnectionStore
    private(set) var catalog: [Plugin] = []
    private(set) var busy: String?
    private(set) var loadError: String?
    private(set) var loading = false
    private var revision = 0
    let icons = MenuIcons()

    private enum GitHubLink: Equatable {
        case disconnected
        case connected([Plugin.Account])
    }

    @ObservationIgnored var onGitHubAccountChange: (() -> Void)?
    @ObservationIgnored private var gitHubLink: GitHubLink? {
        didSet {
            if let oldValue, oldValue != gitHubLink { onGitHubAccountChange?() }
        }
    }

    var pages: [Plugin] { catalog.filter(\.isActivePage) }

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func refresh() async {
        guard let repository = connection.repository else { return }
        revision += 1
        let request = revision
        loading = true
        defer {
            if revision == request { loading = false }
        }
        do {
            let plugins = try await repository.plugins()
            guard revision == request, connection.repository === repository else { return }
            catalog = plugins
            // A failed GitHub status request can omit GitHub from an otherwise valid catalog.
            if let auth = plugin("github")?.auth, connection.isCloud {
                gitHubLink = auth.connected ? .connected(auth.accounts ?? []) : .disconnected
            }
            loadError = nil
            icons.draw(pages.map { ($0.id, $0.iconDataURL) })
        } catch {
            if revision == request && connection.repository === repository && !Task.isCancelled {
                loadError = error.localizedDescription
            }
        }
    }

    func plugin(_ id: String) -> Plugin? {
        catalog.first { $0.id == id }
    }

    func page(named name: String) -> Plugin? {
        pages.first { $0.name == name }
    }

    enum Action {
        case install
        case connect
        case enable
    }

    /// Whether the person can change what the workspace has connected. On
    /// Cloud that is the organization's choice.
    var canManage: Bool {
        connection.canWriteWorkspace && (!connection.isCloud || connection.cloudRole == "admin")
    }

    var canWrite: Bool { connection.canWriteWorkspace }

    /// Whether a connected plugin can be switched off without disconnecting it,
    /// which Cloud keeps per person.
    var offersSwitch: Bool { connection.isCloud && canWrite }

    /// The next step for a plugin, when there is one the person can take.
    func action(for plugin: Plugin) -> Action? {
        guard loadError == nil && canWrite else { return nil }
        if plugin.installed == false {
            guard plugin.origin == "marketplace", plugin.source != nil, canManage else { return nil }
            if plugin.auth == nil { return .install }
        } else if plugin.enabled == false {
            return .enable
        }
        return plugin.canConnect ? .connect : nil
    }

    func status(of plugin: Plugin) -> PluginStatus {
        if plugin.installed == false {
            if canManage { return .notConnected }
            return canWrite ? .adminRequired : .viewOnly
        }
        if plugin.enabled == false { return .disabled }
        if plugin.isConnected { return .connected }
        if plugin.needsConfig || plugin.auth?.kind == "api_key" { return .setupRequired }
        return ["local_sign_in_required", "unavailable"].contains(plugin.auth?.status) ? .unavailable : .notConnected
    }

    /// Takes a plugin's next step. A QR sign-in is returned for the caller to
    /// show; every other step is over when this returns.
    func perform(_ action: Action, on plugin: Plugin) async throws -> PluginQRSession? {
        guard catalog.contains(plugin), self.action(for: plugin) == action else { return nil }
        var qr: PluginQRSession?
        try await change(plugin) { repository in
            switch action {
            case .install: try await repository.installPlugin(plugin)
            case .enable: try await repository.setPluginEnabled(plugin.id, true)
            case .connect: qr = try await self.signIn(to: plugin, through: repository)
            }
        }
        // Cloud says whether a plugin needs a sign-in only once it is added.
        if action == .install, let added = self.plugin(plugin.id), self.action(for: added) == .connect {
            return try await perform(.connect, on: added)
        }
        return qr
    }

    func disconnect(_ account: Plugin.Account, from plugin: Plugin) async throws {
        try await change(plugin) { repository in
            try await repository.disconnectPluginAccount(account.id)
            // The disconnect is authoritative even if the next catalog read fails.
            if plugin.id == "github", connection.isCloud, connection.repository === repository {
                gitHubLink = .disconnected
            }
        }
    }

    func setEnabled(_ enabled: Bool, _ plugin: Plugin) async throws {
        try await change(plugin) { try await $0.setPluginEnabled(plugin.id, enabled) }
    }

    func save(_ values: [String: String], for plugin: Plugin) async throws {
        try await change(plugin) { try await $0.savePluginConfig(plugin.id, values: values) }
    }

    func remove(_ plugin: Plugin) async throws {
        try await change(plugin) { try await $0.removePlugin(plugin.id) }
    }

    /// Reads the catalog again, with what is new in its marketplaces for
    /// someone who can connect them.
    func refreshMarketplaces() async {
        if canManage { try? await connection.repository?.refreshPluginSources() }
        await refresh()
    }

    /// Runs one change at a time and reads the catalog back, whether or not
    /// the server took it.
    private func change(_ plugin: Plugin, _ body: (any SessionRepository) async throws -> Void) async throws {
        guard let repository = connection.repository, busy == nil else { return }
        busy = plugin.id
        defer { busy = nil }
        do {
            try await body(repository)
        } catch {
            await refresh()
            throw error
        }
        if connection.repository === repository { await refresh() }
    }

    /// Signs in to a plugin's provider in the browser sheet. The provider
    /// sends the browser back to the phone, which passes its answer to the
    /// server under the app's own sign-in. GitHub, and a server that does not
    /// know the phone's address, finish without the phone and show it in the
    /// catalog.
    private func signIn(to plugin: Plugin, through repository: any SessionRepository) async throws -> PluginQRSession? {
        var finished = false
        let callback = LoopbackServer { target in
            let response = await repository.finishPluginSignIn(target)
            finished = finished || response.status == 200
            return response
        }
        let port = try await callback.start()
        defer { callback.stop() }
        let start = try await repository.connectPlugin(plugin.id, callbackPort: port)
        guard connection.repository === repository else { return nil }
        switch start {
        case .qr(let session):
            return session
        case .oauth(let url):
            try await browse(url) {
                finished || self.connection.repository !== repository || self.accountsChanged(since: plugin)
            }
            return nil
        }
    }

    /// Shows a page in the browser sheet until the person closes it or, with
    /// the catalog read again each second, there is nothing left to do there.
    private func browse(_ url: URL, until done: @escaping () -> Bool) async throws {
        let browser = Task {
            _ = try await connection.browserAuth.authenticate(url, callbackURLScheme: ServerDiscovery.oidcCallbackScheme)
        }
        let watch = Task {
            while !done() {
                try await Task.sleep(for: .seconds(1))
                await refresh()
            }
            browser.cancel()
        }
        defer { watch.cancel() }
        do {
            try await browser.value
        } catch where ConnectionStore.isUserCancellation(error) {
            // Closed by the person, or above.
        }
    }

    /// A plugin the server left out this time says nothing about its accounts.
    private func accountsChanged(since earlier: Plugin) -> Bool {
        guard let plugin = plugin(earlier.id) else { return false }
        return plugin.auth?.connected != earlier.auth?.connected || plugin.accounts != earlier.accounts
    }

    func reset() {
        revision += 1
        catalog = []
        gitHubLink = nil
        loading = false
        loadError = nil
        icons.reset()
    }
}

/// Where a plugin stands for the person looking at it.
enum PluginStatus {
    case connected
    case notConnected
    case setupRequired
    case disabled
    case adminRequired
    case viewOnly
    case unavailable

    var title: String {
        switch self {
        case .connected: "Connected"
        case .notConnected: "Not connected"
        case .setupRequired: "Setup required"
        case .disabled: "Disabled"
        case .adminRequired: "Admin required"
        case .viewOnly: "View only"
        case .unavailable: "Unavailable"
        }
    }
}
